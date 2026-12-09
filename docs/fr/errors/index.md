# Codes d'erreur

Chaque erreur de Cesia et chaque vérification de cesia check a un code : E pour une erreur, qui arrête le programme ou le
chargement, W pour un avertissement de cesia check. Le code suit le message :

```text
main.ce:3:9: Name "totl" doesn't exist. [E0201]
  3 | io.Print(totl)
    |          ^^^^
  Did you mean total?
```

Chaque page dit ce que veut dire le message, montre un code qui le donne et sa correction, et pourquoi. Dans un terminal,
cesia explain E0201 affiche la page ; cesia explain seul liste les codes. Un code garde son sens d'une version à l'autre.

Les vérifications de cesia check (W) ont chacune un niveau : error, warning ou off. [check] de cesia.toml le fixe, par code
ou par nom :

```toml
[check]
W0103 = "warning"
unused-variable = "error"
```

Un commentaire (* allow W0102 *) sur une ligne, ou sur la ligne du dessus, soustrait cette ligne à une vérification. cesia
check --fix fait les corrections sûres, comme un import à ajouter ou un use jamais lu à retirer ; un éditeur les propose
toutes en corrections rapides. cesia check --json donne chaque marque avec son code et ses corrections.

## La lecture du code

- [E0101](E0101.md) : un fichier qui n'est pas en UTF-8
- [E0102](E0102.md) : un caractère que le langage n'utilise pas
- [E0103](E0103.md) : un texte qui n'est pas fermé
- [E0104](E0104.md) : deux guillemets de suite
- [E0105](E0105.md) : un commentaire qui n'est pas fermé
- [E0106](E0106.md) : un commentaire d'un autre langage
- [E0107](E0107.md) : --> hors d'un exemple
- [E0108](E0108.md) : un nombre trop grand pour 63 bits
- [E0109](E0109.md) : du code qui ne se lit pas
- [E0110](E0110.md) : du code imbriqué trop profondément
- [E0111](E0111.md) : un if sans rien avant son else
- [E0112](E0112.md) : une plage ou une méthode écrite avec deux-points
- [E0113](E0113.md) : une assignation à ce qui n'est pas une variable
- [E0114](E0114.md) : break hors d'une boucle
- [E0115](E0115.md) : return hors d'une fonction
- [E0116](E0116.md) : un nom avec un _
- [E0117](E0117.md) : un ? ou un ! après une espace
- [E0118](E0118.md) : deux ; dans un tableau
- [E0119](E0119.md) : une définition dans une autre
- [E0120](E0120.md) : un struct qui ne se lit pas
- [E0121](E0121.md) : un type sur un paramètre de lambda
- [E0122](E0122.md) : une interface qui ne se lit pas
- [E0123](E0123.md) : un ! sur une valeur
- [E0124](E0124.md) : un use avec des guillemets ou un chemin relatif
- [E0125](E0125.md) : it assigné
- [E0126](E0126.md) : un _ ou un bloc do au mauvais endroit
- [E0127](E0127.md) : une annotation qui n'existe pas
- [E0128](E0128.md) : une annotation au mauvais endroit
- [E0129](E0129.md) : un use avec des accolades après du code

## Les noms, les packages et les use

- [E0201](E0201.md) : un nom qui n'existe pas
- [E0202](E0202.md) : un nom de std/ sans son paquet
- [E0203](E0203.md) : un nom qui cache un paquet
- [E0204](E0204.md) : un nom que le module n'a pas
- [E0205](E0205.md) : un champ ou une méthode privés
- [E0206](E0206.md) : un motif d'une structure qui n'existe pas
- [E0207](E0207.md) : une méthode hors de son paquet
- [E0208](E0208.md) : un nom défini deux fois
- [E0209](E0209.md) : une méthode qui heurte sa structure
- [E0210](E0210.md) : une fonction du fichier qu'on affecte
- [E0211](E0211.md) : une variable lue avant d'avoir une valeur
- [E0212](E0212.md) : des use qui font un cycle
- [E0213](E0213.md) : un dossier sans fichier .ce
- [E0214](E0214.md) : deux use du même nom
- [E0215](E0215.md) : un module qu'on ne peut pas lire
- [E0216](E0216.md) : un module qui n'existe pas
- [E0217](E0217.md) : un paquet de std/ sans std/
- [E0218](E0218.md) : un use qui ne nomme aucun paquet
- [E0219](E0219.md) : un paquet qui ne se charge pas
- [E0220](E0220.md) : un nouveau module pendant que le programme tourne
- [E0221](E0221.md) : un dossier source qui n'existe pas
- [E0222](E0222.md) : un projet pour un Cesia plus récent
- [E0223](E0223.md) : une dépendance modifiée ou absente
- [E0224](E0224.md) : un nom importé écrit avec son paquet
- [E0225](E0225.md) : un nom qui cache un import
- [E0226](E0226.md) : un nom importé en minuscules
- [E0227](E0227.md) : une entrée abîmée du cache

## Les valeurs et les opérations

- [E0301](E0301.md) : une opération sur des valeurs qui ne vont pas ensemble
- [E0302](E0302.md) : un entier au-delà de 63 bits
- [E0303](E0303.md) : une division par zéro
- [E0304](E0304.md) : l'opposé de ce qui n'est pas un nombre
- [E0305](E0305.md) : des valeurs qu'on ne peut pas comparer
- [E0306](E0306.md) : une condition qui n'est ni vraie ni fausse
- [E0307](E0307.md) : un intervalle qui ne peut pas se faire
- [E0308](E0308.md) : un indice qui n'est pas un nombre entier
- [E0309](E0309.md) : un indice en dehors
- [E0310](E0310.md) : un mauvais nombre d'indices
- [E0311](E0311.md) : un indice sur ce qui n'en a pas
- [E0312](E0312.md) : un masque d'une autre taille
- [E0313](E0313.md) : une boucle sur ce qui n'est pas une liste
- [E0314](E0314.md) : in sur ce qui ne peut rien contenir
- [E0315](E0315.md) : des lignes de longueurs différentes
- [E0316](E0316.md) : un tableau de la mauvaise forme
- [E0317](E0317.md) : une clé de dictionnaire qui n'est ni nombre ni texte
- [E0318](E0318.md) : une clé qui n'est pas dans un dictionnaire
- [E0319](E0319.md) : deux clés entre crochets
- [E0320](E0320.md) : un tableau vide là où il faut une valeur
- [E0321](E0321.md) : le dossier courant a disparu
- [E0322](E0322.md) : une assertion qui a échoué
- [E0323](E0323.md) : une méthode len qui ne donne pas un entier
- [E0324](E0324.md) : des valeurs qu'on ne peut pas trier ensemble
- [E0325](E0325.md) : une erreur du système
- [E0326](E0326.md) : une valeur de std/sparse ou std/ode défaite

## Les appels et les arguments

- [E0401](E0401.md) : un appel de ce qui n'est pas une fonction
- [E0402](E0402.md) : un mauvais nombre d'arguments
- [E0403](E0403.md) : un argument manquant
- [E0404](E0404.md) : un nom d'argument qui n'existe pas
- [E0405](E0405.md) : un argument donné deux fois
- [E0406](E0406.md) : un argument du mauvais genre
- [E0407](E0407.md) : un argument hors de ce qu'une fonction accepte
- [E0408](E0408.md) : un argument qu'un paquet de std/ refuse

## Les structs, les interfaces et les types

- [E0501](E0501.md) : un champ ou une méthode qui n'existe pas
- [E0502](E0502.md) : un champ de ce qui n'est pas une struct
- [E0503](E0503.md) : une méthode non appelée
- [E0504](E0504.md) : une méthode statique et une méthode d'instance mélangées
- [E0505](E0505.md) : un From défini à la main
- [E0506](E0506.md) : une struct que From ne peut pas construire
- [E0507](E0507.md) : un type qui n'existe pas
- [E0508](E0508.md) : une interface appelée
- [E0509](E0509.md) : une méthode que deux interfaces donnent
- [E0510](E0510.md) : une valeur du mauvais type

## Les résultats et les match

- [E0601](E0601.md) : un match sans branche pour une valeur
- [E0602](E0602.md) : un motif qui ne convient pas à sa valeur
- [E0603](E0603.md) : un ? en haut d'un fichier
- [E0604](E0604.md) : un ? ou un ! sur ce qui n'est pas un résultat
- [E0605](E0605.md) : un ! sur un Err

## Les permissions et les limites

- [E0701](E0701.md) : une permission que le programme n'a pas
- [E0702](E0702.md) : un accès réseau au-delà de ce qui est permis
- [E0703](E0703.md) : une limite atteinte

## Les fibers, les fichiers, les processus et les sockets

- [E0801](E0801.md) : des fibres qui attendent pour toujours
- [E0802](E0802.md) : un délai dépassé
- [E0803](E0803.md) : une fibre annulée
- [E0804](E0804.md) : un canal fermé
- [E0805](E0805.md) : un fichier, un dossier ou un processus qui échoue
- [E0806](E0806.md) : un processus terminé
- [E0807](E0807.md) : un socket ou un serveur arrêté
- [E0808](E0808.md) : une valeur que les workers ne peuvent pas partager

## Les données : JSON, CSV, colonnes, SQL, journaux

- [E0901](E0901.md) : une valeur que JSON ne peut pas contenir
- [E0902](E0902.md) : une expression régulière qui ne se lit pas
- [E0903](E0903.md) : un champ CSV jamais fermé
- [E0904](E0904.md) : des colonnes qui ne vont pas ensemble
- [E0905](E0905.md) : une instruction SQL ou ses paramètres
- [E0906](E0906.md) : une base ou une connexion fermée
- [E0907](E0907.md) : aucune connexion libre à temps
- [E0908](E0908.md) : un entier SQLite au-delà de 63 bits
- [E0909](E0909.md) : SQLite a reçu ce qu'il refuse
- [E0910](E0910.md) : un plugin de std/sql qui ne se charge pas
- [E0911](E0911.md) : une ligne de journal ou une mesure qui ne se lit pas

## Le C et les packages natifs

- [E1001](E1001.md) : une bibliothèque C qui ne se charge pas
- [E1002](E1002.md) : une fonction C que la bibliothèque n'a pas
- [E1003](E1003.md) : une signature C impossible
- [E1004](E1004.md) : libffi absente
- [E1005](E1005.md) : une structure C qui ne convient pas
- [E1006](E1006.md) : un callback C impossible
- [E1007](E1007.md) : une valeur que C ne peut pas prendre
- [E1008](E1008.md) : un bloc de mémoire C mal utilisé
- [E1009](E1009.md) : du C avant c.Open
- [E1010](E1010.md) : trop d'appels C lents en attente
- [E1011](E1011.md) : un [native] de cesia.toml qui ne se lit pas
- [E1012](E1012.md) : un paquet natif sans moteur
- [E1013](E1013.md) : un moteur qui ne se charge pas
- [E1014](E1014.md) : un bogue d'un paquet natif

## Les outils

- [E1101](E1101.md) : un script de débogueur qui ne convient pas
- [E1102](E1102.md) : un outil sans Main
- [E1103](E1103.md) : un greffon de Cesia qui ne se charge pas
- [E1104](E1104.md) : std/test hors de cesia test
- [E1105](E1105.md) : un test qui a duré trop longtemps
- [E1106](E1106.md) : ce que cesia build ne compile pas encore

## cesia.toml

- [E1201](E1201.md) : un cesia.toml qui ne se lit pas
- [E1202](E1202.md) : une clé deux fois dans cesia.toml
- [E1203](E1203.md) : une table ou un champ que cesia.toml n'a pas
- [E1204](E1204.md) : un champ de cesia.toml qui n'est pas du bon genre
- [E1205](E1205.md) : un cesia.toml sans nom ni tâche
- [E1206](E1206.md) : une tâche qui ne peut pas s'exécuter
- [E1207](E1207.md) : les niveaux de [check]

## Les vérifications du code

- [W0101](W0101.md) : un import jamais lu
- [W0102](W0102.md) : une variable jamais lue
- [W0103](W0103.md) : un paramètre jamais lu
- [W0104](W0104.md) : un nom privé jamais utilisé
- [W0105](W0105.md) : une valeur écrasée avant d'être lue
- [W0106](W0106.md) : du code qui ne s'exécute jamais
- [W0107](W0107.md) : une variable qui en cache une autre
- [W0108](W0108.md) : une condition toujours vraie ou toujours fausse
- [W0109](W0109.md) : la même valeur des deux côtés
- [W0110](W0110.md) : une variable affectée à elle-même
- [W0111](W0111.md) : une clé deux fois dans un littéral
- [W0112](W0112.md) : une branche de match qui ne s'exécute jamais
- [W0113](W0113.md) : une comparaison avec true ou false
- [W0114](W0114.md) : un corps vide
- [W0115](W0115.md) : une boucle qui ne boucle jamais
- [W0116](W0116.md) : une valeur calculée puis jetée
- [W0117](W0117.md) : une division par zéro
- [W0118](W0118.md) : un if dont les branches sont identiques
- [W0119](W0119.md) : une condition deux fois dans une chaîne else if
- [W0120](W0120.md) : un paramètre écrasé avant d'être lu
- [W0121](W0121.md) : un échange qui perd une valeur
- [W0122](W0122.md) : une boucle dont la condition ne change jamais
- [W0123](W0123.md) : un paramètre écrit deux fois
- [W0124](W0124.md) : une variable de boucle jamais lue

## Les vérifications des résultats

- [W0201](W0201.md) : un résultat utilisé comme valeur simple
- [W0202](W0202.md) : un résultat jeté
- [W0203](W0203.md) : un ! manquant dans un type
- [W0204](W0204.md) : un match sans branche pour certaines valeurs
- [W0205](W0205.md) : une fonction typée qui peut finir sur missing

## Les vérifications de cesia.toml

- [W0301](W0301.md) : une permission donnée trop largement
