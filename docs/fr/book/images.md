# Images

Dans ce chapitre, vous lisez des photos et des dessins, vous les rendez plus petits, vous les coupez, vous les tournez,
vous posez un texte ou un logo dessus, et vous les écrivez dans les formats du web, sans leur lieu ni leur appareil sauf
si vous le demandez. [std/image] le fait sur [libvips](https://www.libvips.org), la bibliothèque sous sharp et imgproxy,
dans un processus à lui qu'un fichier abîmé ou hostile ne peut pas quitter : votre programme ne décode jamais lui-même un
octet d'une image.

![Un lac au coucher du soleil, dessiné pixel par pixel par std/image](../../book/images/images-scene.jpg)

Chaque figure de ce chapitre est dessinée par std/image, avec le code qui est à côté.

## Lire une image

[image.Type] dit le format d'un fichier d'après ses premiers octets, jamais d'après son nom : un fichier appelé
`photo.png` qui contient un dessin SVG est un SVG.

```cesia
use std/image
use std/result
use std/text
logo = image.Encode("png", image.New(64, 64, "#3366cc"))!
image.Type(logo) --> "png"
image.Type("<html><body>hello</body></html>") --> missing
```

[image.Read] prend les octets d'un fichier, [image.Open] un chemin (il demande la permission de le lire). Les deux donnent
un `Ok` d'une image, ou un `Err` de `Code` `"format"` pour des octets qui ne sont pas une image que std/image lit. Rien
n'est encore décodé : une image est une liste d'étapes, exécutées toutes ensemble quand vous demandez un résultat.

```cesia
img = image.Read(logo)!
image.Info(img)! then [it.Width, it.Height, it.Format, it.Alpha] --> [64, 64, "png", false]
```

| Format | Lu | Écrit | Notes |
| --- | --- | --- | --- |
| JPEG | oui | oui | progressif avec `progressive = true` ; pas d'alpha (de transparence) : une image transparente est posée sur `background` |
| PNG | oui | oui | une `quality` fait un PNG à palette, comme pngquant |
| WebP | oui | oui | avec perte, sans perte, animé |
| AVIF | oui | oui | AV1 dans HEIF : les plus petits fichiers du web, les plus lents à écrire |
| JPEG XL | oui | oui | recompression sans perte d'un JPEG, avec perte, sans perte |
| GIF | oui | oui | animé ; sa palette faite par libimagequant |
| TIFF | oui | oui | ses pages sont les images d'une animation |
| HEIC | oui | non | HEVC, le codec de HEIC, est couvert par des brevets dont un programme libre ne peut pas donner les licences : écrivez de l'AVIF à la place |
| SVG | oui | non | dessiné par librsvg à `dpi`, dans le worker, sans script, sans fichier et sans réseau |

## Étapes

Une étape donne une nouvelle image ; rien ne s'exécute encore. Les étapes s'enchaînent avec `then`, qui passe l'image
comme argument suivant de l'étape.

### Resize

[image.Resize] prend une largeur, une hauteur, ou les deux, et garde les proportions. `fit` dit comment une image prend
les deux, comme l'`object-fit` de CSS :

```cesia
photo = image.New(1600, 1200)
image.Info(image.Resize(photo, width = 400))! then [it.Width, it.Height] --> [400, 300]
image.Info(image.Resize(photo, width = 200, height = 200, fit = "cover"))! then [it.Width, it.Height] --> [200, 200]
image.Info(image.Resize(photo, width = 4000))!.Width --> 1600
```

![Les quatre fit de Resize à 200 sur 200 pixels](../../book/images/images-fits.png)

- `"inside"`, par défaut : dans les deux ; l'image peut être plus petite d'un côté.
- `"cover"` : remplit les deux et coupe ce qui dépasse, à `position`.
- `"contain"` : dans les deux, sur `background` (transparent par défaut).
- `"fill"` : étirée aux deux, les proportions perdues.

Une image n'est jamais agrandie sauf avec `enlarge = true`. Le filtre est Lanczos 3 par défaut, le plus net ; `kernel`
prend `"nearest"`, `"linear"`, `"cubic"`, `"mitchell"`, `"lanczos2"` et `"lanczos3"`.

Un resize en première étape demande au décodeur une image plus petite : JPEG se décode directement à 1/2, 1/4 ou 1/8 de sa
taille, WebP et HEIF de même. Une photo de 24 mégapixels réduite à 400 pixels de large décode environ un huitième de ses
pixels ; c'est le *shrink-on-load* (la réduction au chargement), et c'est pourquoi une miniature coûte des millisecondes,
pas le temps de toute la photo.

### Recadrages

[image.Crop] coupe un rectangle, compté en pixels depuis le coin en haut à gauche, à partir de 0. [image.SmartCrop] et
`Resize` avec `fit = "cover"` choisissent ce qu'ils gardent : `position = "attention"` garde ce qu'une personne regarde
d'abord (la peau, les couleurs saturées, les bords), `"entropy"` la partie la plus chargée, et `"center"`, `"top"`,
`"bottom-right"` et les autres côtés et coins gardent cette partie-là.

```cesia
image.Info(image.Crop(100, 50, 320, 240, photo))! then [it.Width, it.Height] --> [320, 240]
image.Info(image.SmartCrop(300, 300, photo))! then [it.Width, it.Height] --> [300, 300]
```

![Cover au centre, par attention et par entropie](../../book/images/images-crops.png)

### Tourner, retourner, couleurs

[image.Rotate] tourne de n'importe quel angle, sans perte pour un multiple de 90 ; [image.Flip] fait un miroir,
`"horizontal"` ou `"vertical"` ; [image.Gray] ne garde que la lumière ; [image.Srgb] amène une image d'un autre espace de
couleurs (CMYK, un gamut large, le profil d'un appareil photo) en sRGB, les couleurs du web ; [image.Sharpen] et
[image.Blur] prennent un sigma, en pixels.

```cesia
image.Info(image.Rotate(90, photo))! then [it.Width, it.Height] --> [1200, 1600]
image.Info(image.Gray(photo))!.Bands --> 1
```

L'orientation qu'un téléphone écrit dans l'Exif d'une photo est toujours appliquée à la lecture : un portrait pris de côté
sort droit, et son Exif dit ensuite orientation 1.

### Compose, texte, filigranes

[image.Compose] pose une image sur une autre, à `left` et `top`, ou à une `position` avec une `margin`, avec une
`opacity`, un `mode` de fusion (`"over"`, `"multiply"`, `"screen"`, `"overlay"` et les autres de PDF), ou répétée en
mosaïque. [image.Text] dessine des mots avec Pango et les polices de la machine, le balisage de Pango compris.

```cesia
mark = image.Text("© Celestial 2026", font = "sans bold 20", color = "#ffffffcc")
marked = image.Compose(mark, photo, position = "bottom-right", margin = 14)
image.Info(marked)!.Width --> 1600
```

![Un filigrane en bas à droite](../../book/images/images-watermark.jpg)

### Des pixels que vous calculez

[image.New] fait une toile d'une couleur ; [image.FromPixels] fait une image d'octets qu'un programme a calculés, un octet
pour chaque canal de chaque pixel, ligne par ligne ; [image.Pixels] les redonne.

```cesia
red = {Width: 2, Height: 1, Bands: 3, Bytes: text.FromBytes([255, 0, 0, 255, 0, 0])}
image.Pixels(image.FromPixels(red))! == red --> true
```

### Animations

[image.Read] avec `animated = true` garde chaque image d'un GIF, d'un WebP, d'un AVIF ou d'un TIFF de plusieurs pages ;
[image.Frames] en garde certaines ; [image.Animate] en fait une avec des images d'une même taille. GIF et WebP les écrivent
comme des animations.

```cesia
small = image.New(240, 150, "#202040")
dusk = image.Animate([small, image.Gray(small)], delay = 250)
image.Info(dusk)! then [it.Frames, it.Delays] --> [2, [250, 250]]
```

![Huit images du soir, une animation WebP](../../book/images/images-dusk.webp)

## Écrire

[image.Encode] donne les octets d'un fichier ; [image.Save] en écrit un, son format d'après son extension. `quality` va de
1 à 100 ; `effort` de 1 (le plus rapide) à 10 (le plus petit fichier), sur chaque format, ramené à l'échelle de chaque
encodeur ; `lossless` (sans perte) pour WebP, AVIF et JPEG XL.

```cesia
image.Encode("webp", photo, quality = 80) then result.MapOk(image.Type) --> result.Ok("webp")
image.Encode("avif", photo, quality = 50, effort = 4) then result.MapOk(image.Type) --> result.Ok("avif")
image.Encode("heic", photo) then result.MapErr(it.Code) --> result.Err("format")
```

## Métadonnées

Un fichier ne garde que son profil de couleurs sauf si vous nommez ce qui reste : `keep` liste `"profile"` (par défaut),
`"exif"`, `"xmp"`, `"iptc"` et `"gps"`. Une photo qui sort d'un téléphone dit où elle a été prise, à quelques mètres près,
et le modèle du téléphone ; écrite par std/image, elle ne dit ni l'un ni l'autre. Même avec `"exif"` ou `"xmp"` gardés,
la position part, sauf si `"gps"` est gardé aussi. [image.Metadata] les lit toutes.

```cesia
plain = image.Read(image.Encode("jpeg", photo)!)!
image.Metadata(plain)! then [it.Gps, it.Xmp] --> [missing, missing]
```

## Placeholders

Une page montre quelque chose pendant qu'une photo charge : un *placeholder* (une image d'attente). [image.BlurHash] donne
le [BlurHash](https://blurha.sh) d'une image, environ 28 caractères qu'une page dessine en un flou de ses couleurs ; un
placeholder peut aussi être l'image elle-même, large de 16 pixels, écrite en WebP d'environ 90 octets, que la page montre
en grand et floue (LQIP, low-quality image placeholder).

```cesia
text.ByteLength(image.BlurHash(photo)!) --> 28
```

![Un placeholder de 16 pixels agrandi, à côté de la photo](../../book/images/images-placeholder-fr.png)

Les uploads de Centauri gardent les deux, selon un réglage ; BlurHash par défaut (voir son chapitre sur les fichiers).

## Limites

Chaque image a des limites, vérifiées avant qu'un pixel soit décodé ou fait, d'après la taille que le fichier déclare :

- `pixels`, le plus de pixels d'une image, images d'une animation comptées : 100 000 000 par défaut. Un PNG de 70 octets
  qui dit contenir 100 000 x 100 000 pixels, une *decompression bomb* (une bombe de décompression), s'arrête là avec un
  `Err` de `Code` `"pixels"` ; de même `New`, `Resize` avec `enlarge`, `Compose` et `Animate` au-delà.
- `frames`, le plus d'images d'une animation : 1 000 (`Code` `"frames"`).
- `seconds`, le plus de temps que le programme d'une image peut prendre : 30 par défaut. Au-delà, son worker est arrêté
  et l'image suivante en reçoit un nouveau (`Code` `"time"`).
- `memory`, le plus de mémoire qu'un worker peut prendre : 2 Gio par défaut. Au-delà, l'image échoue, jamais votre
  programme.

[image.Setup] les règle pour toutes les images, avec le nombre de workers et leurs threads ; `Read` règle `pixels`,
`frames` et `seconds` pour une seule. [image.Stats] décrit les workers.

```cesia
image.Setup(seconds = 10, pixels = 50000000) --> result.Ok(missing)
image.Stats().Sandbox --> "seccomp+landlock"
image.Setup(seconds = 30, pixels = 100000000) --> result.Ok(missing)
```

## Le worker et ses murs

Les décodeurs d'images sont de grands programmes en C qui lisent des fichiers d'inconnus : c'est là que les navigateurs et
les téléphones ont trouvé la plupart de leurs failles de sécurité (la faille de WebP de 2023, CVE-2023-4863, exécutait du
code sur tout téléphone qui montrait une image). std/image ne décode jamais dans le processus de votre programme. La
première image démarre `cesia image-worker`, un processus du même binaire, qui charge libvips, prépare ses codecs et ses
polices, puis lève ses murs avant de lire un octet :

![Votre programme, la mémoire partagée et le worker entre ses murs](../../book/images/images-worker-fr.svg)

- *seccomp*, un filtre des appels système dans le noyau : le worker peut calculer, prendre de la mémoire et démarrer des
  threads ; il ne peut pas ouvrir de socket, lancer un programme, démarrer un processus, envoyer un signal dehors, faire
  de la mémoire exécutable, ni écrire ailleurs que dans ses réponses. Un appel que seule une attaque fait (`execve`,
  `socket`, `ptrace` et 50 autres) le tue sur-le-champ.
- *Landlock*, les murs de fichiers de Linux 5.13 et après : de tous les fichiers, il ne lit que les polices.
- des limites du noyau : sa mémoire, la mémoire partagée qu'il peut agrandir, pas de core dump (une copie de sa mémoire
  sur disque, qui garderait la photo de quelqu'un), peu de descripteurs ; pas de nouveaux privilèges ; aucun autre
  processus à vous ne peut lire sa mémoire.

Les octets entrent et sortent par une mémoire partagée, une copie dans chaque sens ; le programme passe par un pipe. Un
worker qui plante, prend trop de temps ou heurte un mur donne un `Err` (`"crash"`, `"time"`), et l'image suivante un
nouveau worker : votre programme continue. La moitié des cœurs (4 au plus) font tourner des workers en même temps ; une
fiber qui demande une image pendant que tous travaillent attend, et les autres fibers continuent.

Ce qui est essayé, à chaque fois que les tests tournent : les bombes ci-dessus, un GIF de 1 500 images, des polyglottes
(des fichiers valides dans deux formats à la fois : un JPEG suivi d'une page avec un script et d'une archive zip ; un GIF
qui est aussi du JavaScript : réécrits, rien après l'image ne reste), un SVG avec un script, des images en `file://` et
`http://`, une entité de `/etc/passwd` et le *billion laughs* (des entités dans des entités), le lieu dans l'Exif et dans
le XMP, une orientation qu'aucun appareil n'écrit, un programme au-delà de ses secondes ; et, dans un processus mis
derrière les mêmes murs, 18 appels qu'un décodeur pris en main ferait, de `socket` et `execve` à un `stat` de
`/etc/shadow`. 200 000 fichiers des neuf formats, changés, coupés, répétés et élargis au hasard, sont passés par le
worker : chaque réponse a été un `Ok` ou un `Err` connu, et aucun worker n'a planté.

Les murs sont ceux de Linux, sur x86-64 et arm64 : std/image tourne sur Linux. Il demande libvips 8.15 ou après
(`libvips` sur Arch et Fedora, `libvips42` sur Debian et Ubuntu) et libffi.

## Vitesse

Une miniature d'une photo de 12 mégapixels (4 032 x 3 024, comme un téléphone les prend), de 400 pixels sur son plus grand
côté, écrite en JPEG de qualité 75 : [voir les mesures](#mesures). Ce que std/image ajoute à libvips, c'est le démarrage
de son worker, l'aller-retour vers le worker, une copie des octets dans chaque sens et les mots du programme ; le
décodage et l'encodage sont ceux de libvips. Ses workers tournent côte à côte : avec des fibers, quatre photos se font en
même temps.

### Mesures

| | les commandes de libvips, `vips` et `vipsthumbnail` | std/image |
| --- | --- | --- |
| une photo, un processus à elle (`vips thumbnail`, `cesia run`) | 146 ms, 20,5 Mio | 138 ms, 24,8 Mio |
| 40 photos dans un processus, 4 threads | 47,7 ms par photo, 35,7 Mio | 52,2 ms par photo, 40,4 Mio |
| la même chose, les deux écrivant des tables de Huffman optimisées | 50,2 ms par photo | 51,8 ms par photo |
| 40 photos, 4 workers d'un thread, par des fibers | 48,9 ms par photo (son seul processus) | 18,9 ms par photo, 158 Mio |

std/image écrit ses JPEG avec des tables de Huffman optimisées (le codage des données du fichier calculé pour cette image
plutôt que pris tout fait), comme sharp le fait par défaut : ces miniatures sont 28 % plus petites, 3,6 Ko au lieu de
5,0 Ko, pour environ 3 ms de plus chacune. Avec le même réglage, la commande de libvips et std/image prennent le même
temps (Mann-Whitney p = 0,11 sur le temps, 0,82 sur le temps du processeur). Un worker démarre en 66 ms, dont 40 pour le
démarrage de libvips lui-même, et garde environ 40 Mio avec libvips et ses codecs.

Les chiffres sont ceux du travail qui a écrit std/image, sur la machine du projet, sur quatre de ses huit cœurs réservés,
médiane de 11 mesures chacun, les deux côtés alternés, pendant que la charge allait de 2,7 à 4,8 ; [Vitesse](speed.md) dit
comment Cesia mesure.
