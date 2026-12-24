# Fibers

Dans ce chapitre, vous faites plusieurs choses à la fois : chercher des pages pendant que d'autres se chargent, servir
beaucoup de clients, empêcher une tâche lente de retenir une rapide. Une [fiber](glossary.md#fiber) est une fonction qui
tourne à côté du reste du programme, avec sa propre stack (la pile de ses appels en cours) : un thread (un fil
d'exécution) que Cesia fait tourner, et non le système. Les fibers sont légères, environ 2,1 KB chacune : un programme
peut en faire tourner cent mille. Elles tournent chacune à son tour sur un cœur : elles tournent
[en concurrence](glossary.md#concurrency-and-parallelism), pas en parallèle, et l'attente de l'une est du temps pour les
autres. Rien n'est marqué : n'importe quelle fonction peut attendre, et le code qui l'appelle ne change pas.

## Spawn et Wait

[fiber.Spawn] lance une fonction dans une nouvelle fiber, et donne aussitôt une tâche. [fiber.Wait] attend que la tâche
finisse, et donne un `Ok` de ce que la fonction a donné :

```cesia
use std/sys
use std/fiber
defn slow(name, seconds)
  sys.Sleep(seconds)
  "$name is ready"
end

start = sys.Now()
bread = fiber.Spawn(() -> slow("bread", 0.2))
cake = fiber.Spawn(() -> slow("cake", 0.1))
fiber.Wait(bread) -->
fiber.Wait(cake) -->
sys.Now() - start < 0.3 --> true
```

Les deux attentes se chevauchent : le tout prend le temps de la plus longue, `0.2` seconde, pas leur somme, `0.3`.

![Une ligne de temps : le programme principal lance bread et cake avec Spawn et attend bread ; bread dort 0.2 s et cake 0.1 s, chacune garée sur un timer, un réveil à heure fixe, en même temps ; cake finit à 0.1 s, bread à 0.2 s et réveille le programme principal, qui reçoit les deux résultats d'un coup : 0.2 s en tout.](../../book/images/fibers-timeline.svg)

## Ce qui attend

Une fiber qui attend laisse tourner les autres : [sys.Sleep], une lecture sur le réseau, un appel à [fiber.Wait],
[fiber.Receive] ou [fiber.Select], un [fiber.Send] sur un channel (un canal qui porte des valeurs d'une fiber à une autre)
plein, une base de données occupée.

### Un long calcul

Un long calcul ne retient pas non plus les autres : tous les millions de pas, un pas étant un appel ou un tour de
boucle, une fiber qui calcule cède la place aux autres fibers prêtes, ce qu'on appelle le
[preemptive scheduling](glossary.md#preemptive-scheduling) (l'ordonnancement préemptif) : personne n'écrit de yield
(l'instruction qui cède la main). Un serveur continue donc de répondre à ses autres clients pendant que l'un d'eux
demande un gros rapport. Ce n'est pas la préemption d'un thread du système, qu'un timer (une minuterie du système) peut
arrêter n'importe où : une fonction de `std/` écrite en OCaml, comme un [list.Sort] d'un million d'éléments, va jusqu'à
sa fin avant qu'une autre fiber ait son tour. La fiber est ici une fonction sans nom sur plusieurs lignes, écrite comme
un [do block](functions.md#do-blocks) après [fiber.Spawn] : `do` seul, puisqu'elle ne prend pas de paramètre, ses
lignes, et `end` :

```cesia
busy = fiber.Spawn() do
  n = 0
  for k in 1..2000000
    n += k
  end
  n
end
sys.Sleep(0.001)
"the program still runs" -->
fiber.Wait(busy) -->
```

## Attendre au plus, et arrêter une fiber

[fiber.Wait] peut attendre un temps au plus : passé ce temps, il donne un `Err` de sorte `"timeout"`, et la tâche continue
de tourner. [fiber.Cancel] l'arrête : la fiber s'arrête à sa prochaine attente, comme un [sys.Sleep], un [fiber.Receive]
ou un appel au réseau, ou au prochain checkpoint d'un long calcul, là où elle laisse tourner les autres. Alors
[fiber.Wait] donne un `Err` de sorte `"cancelled"`, qui dit le fichier et la ligne où était la fiber. Un serveur donne
ainsi un temps à chaque requête. La fiber est écrite ici à l'ancienne, avec `defn ()` jusqu'à `end` dans les parenthèses,
ce qui fait la même fonction :

```cesia
stuck = fiber.Spawn(defn ()
  n = 0
  while true
    n += 1
  end
end)
fiber.Wait(stuck, timeout = 0.05).Error.Kind --> "timeout"
fiber.Cancel(stuck)
fiber.Wait(stuck).Error.Kind --> "cancelled"
```

La boucle n'attend jamais, et elle s'arrête quand même. Ce que la fiber devait faire après son attente, elle ne le fait
pas : du code qui doit finir tourne donc dans une fiber à lui, que rien d'autre ne peut arrêter. C'est ce que fait une
transaction de [sql.Transaction], qui se termine comme le dit sa fonction, même quand la fiber qui l'a commencée est
arrêtée.

## Pmap

[fiber.Pmap] est [list.Map] avec une fiber par élément. Il convient à une fonction qui attend, comme une fonction qui va
chercher une page pour chaque adresse :

```cesia
start = sys.Now()
fiber.Pmap(name -> slow(name, 0.1), ["bread", "cake", "tart"]) -->
sys.Now() - start < 0.3 --> true
```

Trois attentes de `0.1` seconde prennent ensemble environ `0.1` seconde, pas `0.3`. Les résultats arrivent dans l'ordre
de la liste, quel que soit l'ordre dans lequel les fibers finissent.

## Une panic dans une fiber

Un bug dans une fiber n'arrête que cette fiber. Son message est affiché, et [fiber.Wait] donne un `Err` avec le message :
le programme peut donc continuer, l'écrire dans un log, ou s'arrêter.

```cesia
use std/math
broken = fiber.Spawn(() -> math.Div(1, 0))
fiber.Wait(broken).Error.Message -->
```

Un serveur marche ainsi : une requête dont le handler (la fonction qui répond à la requête) a un bug reçoit un `500`, et
les autres requêtes continuent.

### Sur place : Run

[fiber.Wait] cède la place : toutes les autres fibers prêtes tournent avant que l'appelant continue. Une fonction qui lit
un état, en calcule un nouveau et l'écrit peut ne pas le vouloir : une autre fiber pourrait changer l'état entre-temps, et
ce qu'elle a écrit serait perdu. [fiber.Run] fait tourner une fonction tout de suite, dans le tour de l'appelant, et donne
le même `Ok` ou `Err` ; aucune autre fiber ne tourne avant que la fonction finisse :

```cesia
said = fiber.Channel()
fiber.Spawn(() -> fiber.Send("the other fiber", said))

inPlace = fiber.Run(() -> math.Div(1, 0))
inPlace.Error.Message -->
fiber.Receive(said, timeout = 0).Error.Kind --> "timeout"

fiber.Wait(fiber.Spawn(() -> 1)) -->
fiber.Receive(said, timeout = 0) -->
```

L'autre fiber était prête depuis le début : elle n'a pas eu de tour pendant [fiber.Run], et l'a eu à [fiber.Wait].

- Une fonction qui attend, un [sys.Sleep] ou un channel, cède la place à son attente comme partout ailleurs : les autres
  tournent, et l'appelant continue une fois la fonction finie.
- Un long calcul ne donne aucun tour tant que [fiber.Run] le fait tourner : tout le reste s'arrête jusqu'à sa fin, dans une
  page son dessin aussi. Gardez-le court, et donnez un rapport d'une seconde à [fiber.Spawn]. Une boucle de beaucoup de
  petits appels cède toujours la place entre deux d'entre eux.
- Au plus 200 tournent l'une dans l'autre : au-delà, la limite `depth` arrête le programme.

## Channels

Un channel porte des valeurs d'une fiber à une autre, dans l'ordre où elles ont été envoyées : c'est le
[message passing](glossary.md#message-passing) (le passage de messages). [fiber.Channel] en fait un, [fiber.Send] y met
une valeur, et [fiber.Receive] prend la plus ancienne, en attendant qu'il en vienne une s'il est vide. [fiber.Close] dit
que rien de plus ne viendra, et une boucle `for` sur un channel prend ses valeurs au fur et à mesure qu'elles arrivent,
jusqu'à ce qu'il soit fermé :

```cesia
use std/list
use std/result
orders = fiber.Channel()
baker = fiber.Spawn() do
  for product in ["bread", "cake", "tart"]
    fiber.Send(product, orders)
  end
  fiber.Close(orders)
end

made = []
for product in orders
  made = list.Append(product, made)
end
made -->
```

Les valeurs envoyées avant [fiber.Close] arrivent quand même ; un [fiber.Send] après lui est un bug, et arrête sa fiber.
La boucle `for` est du [syntax sugar](glossary.md#syntax-sugar) (une écriture plus courte d'une autre) pour une boucle de
[fiber.Receive], qui donne un `Err` de sorte `"closed"` une fois le channel fermé et vide :

```cesia
orders = fiber.Channel()
fiber.Spawn() do
  fiber.Send("pie", orders)
  fiber.Close(orders)
end

made = []
got = fiber.Receive(orders)
while result.IsOk(got)
  made = list.Append(got.Value, made)
  got = fiber.Receive(orders)
end
made -->
got.Error.Kind --> "closed"
```

### Une limite de temps

[fiber.Receive] peut aussi attendre un temps au plus, et donne alors un `Err` de sorte
`"timeout"` :

```cesia
fiber.Receive(fiber.Channel(), timeout = 0.05) -->
```

### Plusieurs channels à la fois

[fiber.Select] attend sur une liste de channels et reçoit du premier qui a une valeur. Il donne un `Ok` du `Channel` et
de la `Value`, un `Err` de sorte `"closed"` pour un channel fermé et vide, ou de sorte `"timeout"`. Les channels sont
essayés dans l'ordre de la liste : un worker (une fiber qui traite des travaux) peut donc faire passer un arrêt avant
son travail.

```cesia
jobs = fiber.Channel()
stop = fiber.Channel()
worker = fiber.Spawn() do
  done = []
  got = fiber.Select([stop, jobs], timeout = 1)
  while result.IsOk(got)
    done = list.Append(got.Value.Value, done)
    got = fiber.Select([stop, jobs], timeout = 1)
  end
  done
end
fiber.Send("wash", jobs)
fiber.Send("dry", jobs)
sys.Sleep(0)
fiber.Close(stop)
fiber.Wait(worker) -->
```

Le worker a pris les deux travaux au fur et à mesure, puis s'est arrêté quand `stop` a été fermé : un channel fermé n'a
pas de valeur, si bien que [fiber.Select] donne aussitôt son `Err`.

### Un channel d'une taille donnée

Un channel garde autant de valeurs qu'on lui en envoie, et un expéditeur rapide peut remplir la mémoire avant qu'un
destinataire lent le rattrape. Avec une taille, [fiber.Channel] garde au plus ce nombre de valeurs, et [fiber.Send] attend
tant qu'il est plein : l'expéditeur va au rythme de son destinataire. C'est ce qu'on appelle la
[backpressure](glossary.md#backpressure) :

```cesia
tray = fiber.Channel(size = 1)
start = sys.Now()
fiber.Spawn() do
  for k in 1..3
    sys.Sleep(0.1)
    fiber.Receive(tray)!
  end
end
for k in 1..3
  fiber.Send(k, tray)
end
sys.Now() - start > 0.15 --> true
```

La première valeur tient ; la deuxième attend que le destinataire prenne la première, au bout de `0.1` seconde, et la
troisième qu'il prenne la deuxième. Une taille de `0` n'en garde aucune : [fiber.Send] attend qu'un destinataire prenne
sa valeur, si bien que les deux fibers se rencontrent.

### Le signal d'arrêt

[sys.Stops] donne un channel que le premier signal d'arrêt ferme : TERM, INT ou HUP. Une fiber qui attend dessus apprend
l'arrêt aussitôt, et termine son travail elle-même, comme le font les requêtes d'un serveur ; [fiber.Close] ferme de la
même façon un channel à vous :

```cesia norun
use std/io
stops = sys.Stops()
defn worker(jobs)
  while true
    if fiber.Receive(stops, timeout = 0).Error.Kind == "closed"
      return "stopped"
    end
    match fiber.Receive(jobs, timeout = 1)
      result.Ok(job) -> io.Print("done", job)
      else -> missing
    end
  end
end
```

### Quand toutes les fibers attendent

Quand chaque fiber attend une autre fiber, et qu'aucune n'attend l'horloge, le réseau ou un signal, rien ne peut jamais
les réveiller : c'est un *deadlock* (un blocage sans issue). Cesia arrête aussitôt le programme, avec la ligne de
l'attente, plutôt que de rester bloqué :

```cesia fails
lonely = fiber.Channel()
fiber.Receive(lonely)
```

### Des valeurs partagées

En Cesia, les valeurs ne changent jamais sur place, elles sont [immuables](glossary.md#immutability) : deux fibers ne
peuvent donc pas abîmer une valeur qu'elles partagent. Une fiber qui change une liste en fait une nouvelle, et l'autre
fiber garde ce qu'elle avait. Un channel est le moyen de passer la nouvelle. Il n'y a donc pas de *data races*, deux
threads qui écrivent une même mémoire en même temps, ni de locks à prendre (un lock réserve une donnée à un seul à la
fois) : une fiber tourne seule entre deux de ses attentes, sur un cœur.

### Une table que toutes les fibers lisent

Une fiber qui possède un état répond à un message à la fois : ce qu'elle garde ne se perd jamais, et deux fibers ne le
changent jamais en même temps. Mais chaque question est un aller-retour, un message envoyé et sa réponse, et un serveur
qui demande une session et ses limites de débit à chaque requête en paie un à chaque requête. [fiber.Table] garde ce qui
est lu aussi souvent : des valeurs que toutes les fibers lisent et écrivent directement, sans message. Chaque clé, un
texte, garde une valeur jusqu'à une heure, et la table garde au plus tant de clés : au-delà, une nouvelle clé fait
d'abord partir celles dont l'heure est passée, puis celles qui échoient le plus tôt, la plus anciennement écrite d'abord,
jusqu'aux trois quarts. Ce que garde une table peut donc partir à tout moment. C'est un *cache*, une copie gardée près
de soi parce que l'original est loin ou lent, et la vérité vit toujours dans une fiber qui la possède, ou dans une base
de données.

Les sessions d'un serveur et sa limite de 600 requêtes par minute pour chaque adresse, avec une rafale de 150 :

```cesia
use std/fiber
use std/value
sessions = fiber.Table(100000)
limits = fiber.Table(100000)
perAddress = {Per: 600, Period: 60, Burst: 150}
defn handle(ip, cookie, now)
  pass = fiber.Admit(["ip:$ip"], [perAddress], now, limits)
  if not pass.Ok
    return "429, wait $(pass.Retry) seconds"
  end
  user = fiber.Recall(cookie, now, sessions)
  if value.IsMissing(user)
    epoch = fiber.Epoch(sessions)
    user = "ana"   (* what the database says: the fiber waits for it, and others run *)
    fiber.Remember(cookie, user, now + 2, sessions, epoch = epoch)
  end
  "200, hello $user"
end
handle("203.0.113.7", "c0ffee", 1000) -->
fiber.Recall("c0ffee", 1001, sessions) -->
fiber.Recall("c0ffee", 1002, sessions) -->
```

[fiber.Recall] donne la valeur d'une clé, ou missing dès que son heure n'est plus après now, un nombre de secondes que vous
donnez : `sys.Now()`, ou l'horloge d'un test. [fiber.Remember] garde une valeur jusqu'à une heure, [fiber.Forget] retire
une clé et [fiber.Empty] toutes. Une session lue dans la base avant qu'une déconnexion vide la table ne doit pas revenir
après : [fiber.Epoch] compte les fois où une table a été vidée, et Remember avec `epoch` ne garde une valeur que si ce
compte n'a pas bougé depuis qu'il a été pris.

[fiber.Admit] compte une requête dans des limites de débit avec GCRA, le *generic cell rate algorithm* des réseaux ATM
(ITU-T I.371) : une clé garde un seul nombre, l'heure où sa prochaine requête est due, et une requête passe quand elle
arrive au plus tôt à cette heure moins la rafale qu'elle peut prendre d'un coup, `(Burst - 1) * Period / Per` secondes.
Une requête de plusieurs limites, une adresse, un utilisateur et son tenant (le client, l'entreprise, à qui il
appartient), passe toutes ou aucune : une requête refusée par l'une ne compte dans aucune.

Chaque appel sur une table va jusqu'au bout avant qu'une autre fiber tourne, car toutes les fibers tournent sur le thread
principal du programme : aucune ne voit une clé à moitié écrite, et une limite compte chaque requête une fois, quoi que
fassent les fibers autour. Les clés sont réparties par un hash (une empreinte qui choisit la case de chaque clé) à graine
tirée au hasard, pour que personne ne puisse choisir des clés qui tombent toutes dans une même case et rendent chacune
lente : une *algorithmic complexity attack* (Crosby et Wallach, 2003). Chaque processus de `cesia run --workers` a ses
propres tables, sauf si la table est partagée : voir plus bas.

### Une table pour tous les workers d'un serveur

`cesia run --workers 4` sert un port avec quatre processus, les *workers*, chacun avec sa propre mémoire : quatre tables
de limites laisseraient une adresse faire quatre fois ses 600 requêtes par minute, et une déconnexion vue par un worker
laisserait la session dans les trois autres. `shared` nomme une table que tous les workers du serveur tiennent
ensemble :

```cesia
use std/fiber
limits = fiber.Table(100000, shared = "limits")
sessions = fiber.Table(100000, shared = "sessions")
fiber.Admit(["ip:203.0.113.7"], [{Per: 600, Period: 60, Burst: 150}], 1000, limits).Ok -->
```

- [fiber.Admit] compte les requêtes de tous les workers dans les mêmes limites, dans la mémoire que les workers
  projettent ensemble (une *shared memory*, mémoire partagée) : 600 par minute font 600 pour le serveur, toutes ou
  aucune, sous un verrou de cette mémoire qu'un worker tient une fraction de microseconde.
- [fiber.Forget] et [fiber.Empty] atteignent tous les workers : une clé oubliée ou une table vidée dans l'un a disparu
  dans tous à leur appel suivant, et [fiber.Epoch] compte les fois où l'un d'eux l'a vidée, si bien qu'une session lue
  avant une déconnexion faite dans un autre worker reste écartée.
- Les valeurs de [fiber.Remember] restent dans chaque worker, qui les lit là d'où elles viennent : un cache de chacun.
- Hors de `--workers`, une table partagée est celle du processus, comme une autre.

Chaque worker écrit les clés qu'il oublie dans une colonne à lui, que les autres lisent ; ce que tous écrivent, un
verrou ou un compte, change par les opérations *atomiques* du processeur (une lecture et une écriture que rien ne peut
couper). Un verrou porte le numéro du processus qui le tient : un worker qui attend un verrou dont le processus est mort
le reprend. Seules les tables qui se nomment sont partagées : celles de `std/http3` et de `std/live`, qui tiennent les
connexions propres à un processus, ne le sont jamais. Cette mémoire est l'œuvre d'un *plugin* (un morceau de code que le
programme charge quand il en a besoin), `cesia_shared.cmxs`, à côté du binaire comme celui du JIT : un worker le charge
à sa première table, son premier anneau ou sa première métrique partagés, une fois : 0,41 ms (la médiane de 42 workers,
de 0,29 à 1,76 ms ; une deuxième table partagée prend ensuite 4 µs), et un programme qui ne partage rien, ou qui tourne
sans `--workers`, ne le charge jamais.

### Un anneau des dernières valeurs

[fiber.Ring] garde les dernières valeurs poussées, un *ring* (un anneau : la plus vieille cède sa place à la nouvelle),
numérotées à partir de 1, que toutes les fibers poussent et lisent sans message : les dernières lignes d'un journal
qu'une page montre, lues depuis le dernier numéro vu.

```cesia
use std/fiber
log = fiber.Ring(500)
fiber.Push({Route: "/hello", Ms: 0.4}, log) -->
fiber.Push({Route: "/notes", Ms: 1.2}, log) -->
fiber.Since(1, log) -->
```

[fiber.Since] donne les valeurs après un numéro et le numéro de la dernière, `{Seq, Items}` : donnez `Seq` la fois
suivante, et chaque valeur est lue une fois. Un anneau avec `shared` est le même pour tous les workers d'un serveur,
ses valeurs numérotées dans l'ordre où les workers les ont poussées. Il tient des données simples, comme JSON, écrites en
octets (aucun texte JSON n'est fait) : textes, nombres, booléens, missing, listes et maps de ceux-ci. Une valeur en
revient comme [json.Parse] lirait [json.Text] d'elle : un struct comme la map de ses champs publics, une clé de map comme
son texte, un tableau de plusieurs dimensions comme des listes de listes ; mais un float garde ses bits, NaN aussi, et un
texte ses octets. Une valeur y prend 1 008 octets au plus (un nombre 9, un texte 3 et ses octets, une liste ou une map 3
et ses valeurs, une clé comme un texte) ; une plus longue est gardée comme un `{Message}` qui le dit, et une fonction ou
un handle ne peut pas y aller (une panique).

## Pour aller plus loin

- C. A. R. Hoare, *Communicating Sequential Processes*, 1978 : les channels, et la rencontre d'un envoi et d'une réception
  qu'est un channel de taille 0.
- The Go Programming Language Specification : les buffered channels (les channels d'une taille donnée), `close` et
  `select`, que Cesia suit.
- KC Sivaramakrishnan et al., *Retrofitting Effect Handlers onto OCaml*, 2021 : ce qu'est chaque fiber à l'intérieur.
- Joe Armstrong, *A History of Erlang*, 2007 : des processus qui se relaient au bout d'un nombre de pas compté.
- Recommandation ITU-T I.371, *Traffic control and congestion control in B-ISDN* : GCRA, les limites de débit de
  [fiber.Admit].
- Scott A. Crosby, Dan S. Wallach, *Denial of Service via Algorithmic Complexity Attacks*, 2003 : pourquoi les clés d'une
  table sont réparties par un hash à graine tirée au hasard.
- nginx, *ngx_http_limit_req_module* et ses zones de mémoire partagée : des limites de débit que tous les workers d'un
  serveur comptent ensemble, et un verrou que le master libère quand un worker meurt.

Chacun avec son lien dans [Références](references.md#fibers-et-channels) ;
[Sous le capot](internals.md#les-fibers-et-le-scheduler) montre le scheduler (la partie qui décide quelle fiber
tourne ensuite).

## La suite

Vos programmes font plusieurs choses à la fois. Le chapitre suivant, [SQLite](sqlite.md), garde leurs données dans une
base de données.
