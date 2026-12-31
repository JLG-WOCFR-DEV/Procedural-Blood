# Procedural-Blood : roadmap

Moteur natif de films procéduraux organiques (microscopie, pellicule scientifique), écrit en
[Blood](https://github.com/anomalyco/blood) `0.0.26`, rendu par Metal sur Mac mini M4.

**Règle de lecture.** `[x]` : livré *et* vérifié par un test, une mesure ou un contrôle visuel. `[~]` : livré en
partie, le manque est écrit. `[ ]` : à faire. Une cible n'est jamais présentée comme une mesure.

| Jalon | Contenu | État |
|---|---|---|
| M1 | Horloge déterministe, contrat GPU, optique v1, cellules, export PNG16 | fait |
| M2 | Un seul command buffer, optique v2, export FFmpeg pipeliné, `film.json`, hot-reload | fait |
| M3 | Six générateurs, simulations à checkpoints | fait, corrigé en M4 (voir § 2) |
| M4 | Transitions G-buffer, champs, pistes, audio, titres, film `launch_01` | fait |
| **M5** | **Budgets GPU, Physarum à agents, serveur MCP, archivage, master 4K60** | **fait, trois réserves (voir § 4)** |
| M6 | Lever les réserves de M5, studio interactif, puis graphe nodal | **en cours** : budgets 4K, studio, graphe typé et application faits (voir § 5) |
| M7 | Satellite JEPA **optionnel** : carte visuelle des presets, critique temporel | **à l'étude**, après M6, soumis à un Go/No-Go (voir § 6) |

Les [idées d’amélioration](#idées-damélioration) restent à choisir, indépendamment de M7.

---

## 1. Ce que M4 apporte

Un film complet se décrit dans un seul fichier, [`films/launch_01.json`](films/launch_01.json) : 25,5 s, 1 530 images,
six générateurs, cinq transitions, deux LUT, titres, champs, pistes animées et bande-son.

- [x] **Transitions avant l'optique.** Les G-buffers des plans A et B sont fusionnés, puis une seule chaîne optique les
  photographie. Types : `dissolve`, `depth` (masque de profondeur), `noise` (membrane fBm), `focus_whip`, `transfer`
  (les cellules de A deviennent les primordia de B). Le fondu commence sur la coupe : la durée du film et les points de
  coupe ne bougent jamais.
- [x] **Champs façon Cavalry** (`core/fields.blood`) : `radial`, `linear`, `wave`, `noise`, appliqués à la taille,
  l'opacité ou l'apparition à ressort (`reveal`). Mêmes formules en Blood et en Metal.
- [x] **Pistes nommées** : 24 paramètres animables par clés, courbes de Bézier comprises, et rampes de vitesse.
- [x] **Audio déterministe** : FFT de Hann centrée sur chaque image, bandes `sub`/`bass`/`mid`/`high`/`onset`. Bande-son
  chargée depuis un fichier ou synthétisée d'après le montage (`"audio": "synth"`), muxée dans l'export.
- [x] **Graphismes scientifiques** : titres, légendes, barre d'échelle calibrée en µm, réticule. Le texte passe par
  CoreText, `pkg/svg` ne sachant pas le mettre en page ; il reçoit la LUT, le vignettage et le grain comme l'image.
- [x] **LUT par plan**, fondue pendant les transitions (`petrol_emerald`, `amber_sepia`).
- [x] **Fautes de frappe refusées** : une clé inconnue ou une valeur invalide dans `film.json` est nommée, pas ignorée.
- [ ] Propriétés de timeline couvertes par `pkg/verify`. Elles le sont pour l'instant par des tests classiques.

### Vérifications

| Contrôle | Résultat |
|---|---|
| `blood test` / `blood lint` / `blood check` | 40 tests sur 40, 0 remarque, propre |
| Déterminisme de `launch_01` (1080p, `--strict --verify`) | **1 530 images sur 1 530** identiques bit à bit en ordre inverse, transitions et simulations comprises |
| Export 1080p H.264 + AAC | 1 530 images, vidéo et son de 25,5 s, -16,0 LUFS, crête -1,0 dBFS |
| Fenêtre interactive | code compilé et testé, **non relancée à l'écran en M4** |

---

## 2. Audit de M3 : ce qui était faux ou cassé

| Constat | Correction en M4 |
|---|---|
| L'export PNG ignorait l'échec d'une image et écrivait du noir sans erreur (depuis M1) | L'export s'arrête avec le numéro d'image et la raison donnée par Metal ; les simulations touchées sont invalidées |
| Motif de grille autour des formes claires : flou de halation sous-échantillonné | Vraie gaussienne, chaque texel couvert |
| Le flou de mouvement rendait net ce qui était hors mise au point | Il échantillonne l'image après la profondeur de champ |
| Fond noir brûlé en blanc plat (fougère, nervures) | Diffusion amortie, gradient de Sobel, paroi et lumière du vaisseau distinctes |
| Fougère : pennes d'un seul côté, facettées | Deux côtés alternés, deux fois plus de segments |
| Vogel : disques superposés quand la torsion monte | Rayon borné par la distance au plus proche voisin |
| Temps par passe *recalés* pour totaliser le temps de l'image, simulation non comptée | Horodatages GPU bruts, passe `sim` séparée |
| « 100 % bit-exact » annoncé pour tout le film, prouvé sur quelques plages seulement | Film entier vérifié (tableau ci-dessus) |
| « Physarum » : en réalité un champ de traînée advecté, sans agents ; « MacCormack » : en réalité un RK2 semi-lagrangien | Documentation corrigée ; la version à agents est en M5 |

---

## 3. Performances

**Aucune mesure de M5 n'a pu être prise sur une machine au repos** : d'autres travaux occupaient le GPU de 88 à 99 %
avant chaque passe. Les tableaux donnent la somme des meilleurs temps de chaque passe de rendu sur trois tours, ce qui
réduit l'effet des voisins sans l'annuler.

### M4 et M5 à charge égale (1080p, `--strict`)

Passes prises en alternance sur les deux versions, meilleur des deux.

| Fenêtre de `launch_01` | M4 | M5 | `gen` M4 → M5 | `sim` M4 → M5 |
|---|---|---|---|---|
| `cells` | 17,4 ms | 13,7 ms | 10,5 → 7,4 | |
| `vogel` | 10,5 ms | 10,1 ms | 2,8 → 2,9 | |
| `laminar` | 17,4 ms | 10,3 ms | 3,6 → 1,2 | 5,9 → 2,0 |
| `voronoi` | 23,3 ms | 10,2 ms | 16,2 → 4,1 | |
| `fern` | 11,2 ms | 8,1 ms | 4,5 → 2,2 | |
| `venation` | 19,4 ms | 11,7 ms | 5,1 → 2,5 | 6,6 → 2,1 |
| transition la plus lourde (`focus_whip`, puis `transfer`) | 36,5 ms | 19,9 ms | | |

### Face aux cibles (meilleure passe relevée en M5, machine chargée)

| Mesure | 1080p | 4K | Cible | État |
|---|---|---|---|---|
| Image simple la plus lourde (`cells`) | 8,5 ms | **37,9 ms** | ≤ 8,5 / ≤ 30 ms | tout juste tenu en 1080p, **non tenu en 4K** |
| Autres images simples | 4,9 à 7,1 ms | 19,3 à 27,1 ms | ≤ 8,5 / ≤ 30 ms | tenu |
| Transition la plus lourde | 13,1 ms | **53,0 ms** (`transfer`) | ≤ 16 / ≤ 50 ms | tenu en 1080p, **`transfer` dépasse en 4K** |
| Pas de simulation | 1,3 à 1,8 ms | 1,3 à 1,8 ms | ≤ 2 ms | tenu (grille fixe) |
| Mémoire GPU, bench de `launch_01` | 352 Mio | 818 Mio | ≤ 500 / ≤ 1 000 Mio | tenu |
| Mémoire GPU, export ProRes 4K | | 913 Mio | ≤ 1 000 Mio | tenu (M4 : 1 263 Mio) |

Références enregistrées : [`bench/launch_01_1080p.json`](bench/launch_01_1080p.json) et
[`bench/launch_01_2160p.json`](bench/launch_01_2160p.json), marquées `quiet: false`. Les deux
dépassements en 4K sont corrigés en M6 (§ 5).

---

## 4. M5 : ce qui est livré, et ce qui manque

1. [~] **Banc fiable** : `pblood suite` mesure chaque générateur et chaque transition, écrit du JSON, compare à une
   référence et signale une machine chargée. **Critère non atteint** : les « deux passes au repos à moins de 5 % » n'ont
   pas pu être faites, la machine n'ayant jamais été au repos. Sous charge, l'écart va jusqu'à 37 %.
2. [x] **Voronoi** trié par tuile : `gen` à 3 ou 4 ms (≤ 6 visé).
3. [x] **Simulations sur grille fixe** de 1 080 lignes : même forme en 720p, 1080p et 4K, contrôlée à l'œil et par PSNR
   (30 à 38 dB, grain compris) sur les trois simulations.
4. [x] **Mémoire 4K** : 913 Mio au plus haut. Alias entre le G-buffer B et l'optique, et mémoire réservée à la seule sortie
   utilisée.
5. [x] **Physarum à agents** : 262 144 agents, 120 pas par seconde de film, dépôts entiers atomiques. Les agents
   s'éveillent au passage d'un front de croissance, puis suivent les règles de Jones (2010) avec une répulsion en cas de
   surpeuplement. 1 440 images sur 1 440 identiques en ordre inverse.
6. [x] **Serveur `pblood mcp`** : onze outils. Un client de test a créé, corrigé, vérifié et exporté un film de trois
   plans, et treize requêtes invalides ont été refusées. Pas encore essayé avec un vrai agent.
7. [x] **Archivage** : FFV1 RGB 16 bits (redécodé et comparé bit à bit), EXR linéaire et passes G-buffer (relus par
   OpenEXR, FFmpeg et un lecteur indépendant), `--resume` qui ne garde que les fichiers intacts du même travail.
8. [~] **Master 4K60 de `launch_01`** en ProRes 4444 : 7,4 Gio, 1 530 images sur 1 530 identiques bit à bit en ordre
   inverse. **Non relu dans DaVinci Resolve**, qui n'est pas installé sur ce Mac.

Corrigé au passage : depuis M2, les exports ProRes, HEVC et H.264 n'indiquaient ni leurs primaires ni leur courbe de
transfert.

La fenêtre interactive a changé en interne (mémoire d'affichage) : elle a été rouverte et remplacée par
le studio en M6.

| Contrôle | Résultat |
|---|---|
| `blood test` / `blood lint` / `blood check` | 55 tests sur 55, 0 remarque, propre |

## 5. M6 : lever les réserves, studio, puis graphe nodal

- [x] **`cells` et `transfer` en 4K.** M5 et version actuelle mesurées en alternance, en `--strict`, somme des meilleures
  passes sur deux tours, machine chargée :

  | 4K, `launch_01` | M5 | M6 | Cible |
  |---|---|---|---|
  | `cells` | 37,4 ms | **26,4 ms** (`gen` 19,4 → 9,5) | ≤ 30 ms |
  | `transfer`, plan A encore visible | 57,3 ms | **33,8 ms** | ≤ 50 ms |
  | `transfer`, milieu | 52,6 ms | **18,2 ms** | ≤ 50 ms |
  | `transfer`, plan B apparu | 55,3 ms | **31,6 ms** | ≤ 50 ms |
  | `focus_whip`, début / fin | 41,3 / 41,5 ms | **27,3 / 34,2 ms** | ≤ 50 ms |

  - Cellules : les constantes de flou et de membrane sont calculées une fois par cellule ou par tuile, et chaque cellule
    s'arrête à son contour réel. Image à 88 dB ou plus de celle de M5 (pire écart isolé : 4 % sur un pixel).
  - Transitions : un plan entièrement caché n'est plus rendu. Le résultat est identique bit à bit avec et sans ce saut
    sur les 134 images de `transfer` et de `focus_whip`.
  - `launch_01` identique en ordre inverse : 1 530 images sur 1 530 en 1080p, et 166 sur 166 en 4K autour des deux
    transitions modifiées.
  - Non remesuré au calme : le milieu de `focus_whip`, où les deux plans sont visibles (44,9 ms en M5), désormais le
    moment le plus cher, ainsi que `noise`, `dissolve` et `depth` (36 à 39 ms en M5), dont les plans restent tous rendus.
- [ ] **Autres réserves de M5** : références de performance refaites sur une machine au repos (`suite` mesure maintenant
  `transfer` au début, sa ligne n'est plus comparable aux références de M5), master relu dans
  Resolve sur une machine qui l'a. Le master existant a été rendu avec le shader de M5.
- [x] **Studio léger** (`pkg/ui`, remplacé depuis par une application, voir « Monter et comparer dans le studio »). Curseurs en direct sur le plan courant, clés d'animation, bande de timeline (plans,
  transitions, forme d'onde, clés), histogramme calculé sur le GPU.
  - Les réglages passent par la même fonction d'édition que le MCP. `⌘S` n'écrit que les valeurs touchées. Annulation, refus
    d'écraser un fichier modifié ailleurs, copie de secours à la fermeture.
  - Vérifié par 13 tests et par des scripts d'événements (`--replay`) joués dans la vraie fenêtre et sans fenêtre, avec les
    mêmes résultats. Le panneau coûte moins d'1 ms de processeur par image.
  - Les exports sont inchangés : 7 images sur 7 identiques au commit précédent.
- [x] **Graphe typé** (`graph/`, cycles trouvés par `pkg/graph`) : douze types de nœuds (`clock`, `field`, `track`,
  `soundtrack`, `audio`, `generator`, `feedback`, `merge`, `optics`, `overlay`, `transition`, `output`).
  - **Une seule source** : le graphe est une vue de `film.json`, pas un second format. Les cinq films du dépôt font
    l'aller-retour sans changer ; un test vérifie que chaque réglage d'un plan appartient à un nœud et un seul.
  - **Refus nommés** : mauvais type de fil, entrée manquante, nœud qui n'atteint pas la sortie, cycle hors `feedback` (le
    chemin est donné), simulation sans mémoire, mémoire branchée ailleurs.
  - **Mêmes nœuds partout** : `pblood graph` dans les deux sens, et trois outils MCP (`inspect_graph`, `edit_graph`,
    `create_from_graph`). Une réécriture s'applique en entier ou pas du tout.
- [x] **Couches dans un plan** (`layers`), sans quoi `merge` n'aurait rien eu à commander : jusqu'à deux spécimens de plus,
  fusionnés dans le G-buffer avant l'optique (`stack`, `depth`, `noise`), y compris pendant une transition.
  - Exemple : [`films/layers_01.json`](films/layers_01.json). Rendu à rebours identique bit à bit sur ses 780 images en 720p.
  - Les films sans couche sont inchangés : 7 images témoins de `launch_01` sur 7 identiques au commit précédent.
  - Coût en 4K `--strict`, médianes relevées GPU libre, **avant** la dernière optimisation :

    | Plan 4K | Total | Passe des couches | Simulation |
    |---|---|---|---|
    | `cells` seul | 22,3 ms | | |
    | `cells` + `fern` | 35,5 ms | 13,1 ms | |
    | `cells` + `physarum` | 41,0 ms | 15,8 ms | 11,4 ms |
    | `cells` + `fern` + `cells` | 51,9 ms | 29,6 ms | |

    Une couche coûte donc son générateur, plus environ 7,5 ms de fusion. Depuis, la fusion saute les pixels où la couche est vide : la
    passe baisse de 10 à 40 % selon la charge de la machine, en mesures alternées. Chiffres absolus à reprendre au calme. Mémoire GPU : 480 → 623 Mio
    avec des couches, 826 Mio avec le physarum.
- [x] **Empreintes de référence** (`pblood golden`). `--verify` compare un rendu à lui-même ; ceci le compare au passé, donc
  détecte aussi un changement venu du shader, du moteur, de macOS ou du GPU.
  - 54 images d'un film dédié (sept générateurs, quatre modes, cinq transitions, trois fusions et leurs réglages animés, quatre
    champs, spécimens qui se poursuivent d'un plan à l'autre) en 1080p `--strict`, rendues dans les deux sens. Un test refuse un
    film de référence qui ne couvrirait plus tout.
  - Deux empreintes par image : la scène (G-buffer) et l'image finale, pour savoir d'où vient l'écart. Elles sont rangées par
    version de macOS et par GPU ; une seule est enregistrée à ce jour (macOS 27.0.1, M4).
  - Contrôlé par trois erreurs volontaires, toutes trouvées : grain modifié de 0,04 %, dérive du Voronoi modifiée de 0,01 %,
    un pas sauté à la reprise d'un checkpoint.
  - La 4K et l'EXR ont depuis leurs propres images ([justesse des images](#justesse-des-images)). Non couverts : `--fast` et l'encodage vidéo.
- [x] **Checkpoints des simulations.** Le cache gardait les huit derniers, soit 4 s de film : au-delà, un retour en arrière
  rejouait presque tout, dans un seul command buffer, et deux simulations ensemble se chassaient l'une l'autre. Il garde maintenant les
  plus utiles : serrés près de la tête de lecture, espacés plus loin, et cédés d'abord par les simulations délaissées.
  - Lecture à rebours, en pas rejoués. « Après » est mesuré dans le moteur, sauf la dernière ligne ; « avant » et la dernière ligne
    viennent d'un modèle de la règle, qui retrouve les valeurs mesurées à 0,3 % près.

    | Plan | Pire image, avant → après | Total, avant → après |
    |---|---|---|
    | une simulation, 24 s | 1 200 → **329** | 24 306 → 22 799 |
    | deux simulations, 6 s | 480 → **179** | 23 737 → 11 076 |
    | trois plans simulés de 4 s | 239 → **180** | 10 775 → 10 844 |
    | deux simulations, 24 s | 2 640 → **1 139** | 1 709 617 → 61 543 |

  - Une relecture de plus de 30 pas part en plusieurs command buffers, pour ne plus bloquer le GPU d'un seul tenant. Son temps est
    compté dans la passe `sim`. Mémoire inchangée : toujours huit checkpoints.
  - Images identiques à celles d'avant : `pblood golden`, et trois films d'essai (2 520 images), eux-mêmes identiques à rebours.
    `render --verify` affiche désormais le nombre de pas rejoués.
- [x] **Sauts dans les simulations, dans le studio.** Pendant les pauses, un état de travail séparé fait avancer les simulations du film par
  petits lots et en garde 16 états au plus, répartis sur tout le film, en plus des huit checkpoints. La lecture en garde aussi au passage.
  - **24 sauts au hasard**, contre un moteur neuf sans ces états. Pas rejoués par saut ; les temps, relevés machine chargée, sont des ordres de grandeur :

    | Film | Pas, moyenne | Pas, pire saut | Temps moyen | Préparation |
    |---|---|---|---|---|
    | `laminar`, 26 s | 145 → **57** | 522 → **108** | 417 → 184 ms | 5 s |
    | `venation`, 26 s | 145 → **57** | 522 → **108** | 582 → 225 ms | 6 s |
    | `physarum`, 26 s | 145 → **57** | 522 → **108** | 605 → 265 ms | 10 s |
    | quatre plans, quatre simulations | 307 → **97** | 1 162 → **260** | 1 545 → 449 ms | 21 s |

  - Images identiques bit à bit à celles du moteur sans ces états. Mémoire : 17 Mo par état, 21 pour `physarum`, soit 330 Mio au plus.
  - La taille des lots suit le temps qu'ils prennent, pour que la fenêtre reste réactive. Dans le studio, la préparation du film `laminar`
    prend ainsi 10 s, contre 5 s d'une traite.
  - Reste : un saut fait avant la fin de la préparation part de l'état le plus proche déjà gardé ; changer un réglage d'une simulation refait
    sa préparation ; plus le film est long, plus les états sont espacés. L'export et le MCP n'en ont pas besoin et n'en gardent pas.
- [x] **Feedback libre : une traînée par plan.** Un générateur non simulé, celui du plan ou une couche, reprend sa propre image de
  l'instant d'avant, affaiblie et déplacée (`trail` : `seconds`, `amount`, `drift_x`, `drift_y`, `grow`, `spin`). Dans le graphe, c'est
  le nœud `feedback` déjà présent, qui porte ces réglages. Même chose dans l'éditeur (bouton `trail`) et le MCP.
  - **Ordre de lecture** : l'état avance d'un pas par image sur une grille de 720 lignes ; Blood recompose les entrées des pas manquants,
    six checkpoints au plus. Rendu à rebours identique bit à bit, transitions comprises.
  - **Rien n'a bougé pour les films existants** : sans traînée, ancien et nouveau moteur donnent les mêmes 61 images du film de
    référence allongé de deux plans. Ce qui ne bouge pas ne laisse rien : l'image nette n'est pas touchée.
  - **Coût**, machine chargée, donc en ordre de grandeur, sur quatre plans d'essai :

    | | 1080p | 4K |
    |---|---|---|
    | pas de la traînée (GPU) | 2,0 à 2,5 ms, 3,8 ms au pire | le même |
    | affichage (GPU) | 0,5 à 1,5 ms | 1 à 6 ms |
    | mémoire GPU | + 169 Mio | + 169 Mio |

    Le processeur ajoute environ 0,5 ms par image. Un saut rejoue les pas depuis le début du plan ou le checkpoint le plus proche :
    380 pas en 0,75 s au premier affichage.
  - Une grille de 1080 lignes coûtait 5 ms par pas et 375 Mio pour une image moins propre en 4K : écartée.
- [x] **Intensité de la traînée animable.** Le paramètre `trail` suit des images-clés ou le son, dans un plan comme dans une couche ; dans le
  graphe, ces signaux entrent dans le nœud `feedback`. L'intensité ne sert qu'à l'affichage : l'état avance pareil, aucun pas n'est
  rejoué, et rien n'est affiché à 0. Les 61 images de référence étaient identiques avant l'ajout de deux traînées animées au film ;
  ensuite, seules les 7 images qui les montrent ont changé.
- [x] **Saut lointain dans un plan à traînée, dans le studio.** L'image arrive d'abord avec une traînée raccourcie (deux fois `seconds`),
  puis la traînée entière se calcule par lots de 10 pas pendant la pause et l'image est redessinée. L'état raccourci porte le numéro du
  pas d'où il est parti (`TrailU.since`) : une image d'export ne peut pas s'en servir.
  - **Saut à 24 s dans un plan de 26 s**, machine chargée, essais courts : 2,3 à 3 s avant ; 0,31 s (traînée d'une seconde) et 0,40 s (deux secondes) maintenant.
  - **Écart avant la finition**, en niveaux sur 255 : 0,1 au plus sur `vogel`, 0,4 sur une couche `cells` ; sur la fougère en fond noir, 46 au
    pire, 0,14 % des valeurs étant à plus d'un demi-niveau. Après : aucune valeur ne diffère de celles d'un moteur neuf, transition comprise.
  - Une borne fixe pour tous les rendus a été écartée : à quatre fois `seconds` l'écart tombe à 0,1 niveau, mais une image n'aurait plus été
    la même selon qu'on y arrive en lisant ou en sautant.
- [x] **Une traînée par générateur.** Le plan et chacune de ses deux couches peuvent laisser la leur : trois par plan, six pendant une
  transition. Le moteur garde deux états, ou autant que l'image en montre, et trois checkpoints par traînée ; il rend le reste après 120 images.
  - **Vérifié** sur un film à six traînées en transition : 16 sauts au hasard, 200 images à rebours et trois finitions après saut
    raccourci donnent les images de la lecture, bit à bit.
  - **Coût**, machine chargée, meilleures valeurs relevées en 1080p : 2,2 ms de GPU par traînée et par image, 6,6 à 7,4 ms pour trois. Mémoire :
    70 Mio par traînée, de 291 à 670 Mio en tout dans l'essai selon que le film en montre une ou six.
  - **Défaut corrigé au passage** : en pause dans une transition à deux traînées, modifier un seul des deux plans faisait jeter l'état
    de l'autre, et l'image était refusée. Les traînées d'une image ne se prennent plus leur place.
  - Film de référence allongé d'un plan à trois traînées : 66 images. L'ancien moteur donne les mêmes 61 premières.
- [x] **Mouvement de la traînée animable.** `trail_drift_x`, `trail_drift_y`, `trail_grow` et `trail_spin` suivent des images-clés ou le son, dans
  un plan comme dans une couche, dans le graphe (nœud `feedback`), l'éditeur et l'onglet `look`. Chaque pas prend les valeurs de sa propre
  image : l'état ne dépend toujours que du numéro d'image.
  - **Vérifié** avec six traînées animées à la fois, son compris : 16 sauts, 200 images à rebours et trois finitions identiques à la
    lecture, bit à bit. Le film de référence d'avant donne les mêmes 66 images ; son dernier plan anime maintenant ces réglages.
  - **Coût** : aucun pas ni aucune mémoire de plus. La clé d'une traînée qui écoute le son se calcule plus vite qu'avant : composer une
    image à trois traînées passe de 258 à 71 µs dans l'essai.
  - Contrairement à l'intensité, changer un de ces réglages refait la traînée.
- [x] **Traînée faite de l'image d'un autre générateur.** `trail.of` (`shot`, `layer0`, `layer1`) ; dans le graphe et l'éditeur, le fil qui entre dans
  le nœud `feedback`. La traînée reste avec le générateur qui la porte : son plan de netteté, sa lumière, sa fusion, ses réglages de mouvement.
  - **Moteur Metal inchangé** : Blood lui donne les entrées de l'autre générateur à chaque pas. Même coût qu'une traînée ordinaire.
  - **Vérifié** sur un film à six traînées dont quatre reprennent une autre image : 16 sauts, 200 images à rebours et trois finitions
    identiques à la lecture, bit à bit. Le film de référence d'avant donne les mêmes 66 images.
  - Retirer une couche, ou en faire une simulation dans l'éditeur, retire les traînées faites de son image. L'image d'une simulation ne peut pas
    être reprise : il faudrait rejouer ses pas avec ceux de la traînée.
- [x] **Film de démonstration des traînées** : `films/wake_01.json`, 21,8 s avec le son, quatre plans. Une traînée qui repart en arrière, le sillage
  d'une fougère montré avant la fougère, un sillage qui s'ouvre sur les basses, puis trois traînées à la fois. Aucun changement du moteur.
- [ ] **Limites restantes du feedback et des couches.** La durée d'une traînée (`seconds`) est fixe dans un plan. Un générateur
  peut reprendre l'image d'un autre, mais pas celle d'une simulation. Hors du studio, un saut
  lointain rejoue tout ce qui précède ; dans le studio, une traînée de 10 s ne gagne rien avant 20 s de plan.
  Le mode du microscope, l'exposition et l'étalonnage restent ceux du plan : l'optique ne passe qu'une fois, sur la scène fusionnée.
- [x] **Noms de nœuds conservés.** Un nom donné dans l'éditeur, dans un graphe ou par un agent (`rename`) est écrit dans le film, à
  côté de ce qu'il désigne, et suit son nœud quand les plans bougent. Les nœuds sans nom gardent celui de leur rang, et un film
  que personne n'a nommé ne change pas d'un octet. Deux copies d'un même plan : la première garde le nom.
- [x] **Lumière, spécimen et son par couche.** `stain` (absorption), `relief` (déphasage, contraste inversé si négatif) et `glow`
  (lumière propre) agissent sur une seule couche, à la fusion. Clés et bandes audio pilotent ces trois réglages, ceux de la
  fusion, et `density`, `scale`, `wobble` si la couche n'est pas simulée. Même chose dans le graphe, l'éditeur et le MCP.
  - Exemple : [`films/pulse_01.json`](films/pulse_01.json), identique bit à bit à rebours en 960x540.
  - Rien n'a bougé pour les films existants : les 50 images de référence étaient identiques avant l'ajout de deux plans au film de
    référence, qui en compte maintenant 54.
- [x] **Un vrai agent au montage.** Claude Opus 5.6, avec les seuls outils de `pblood mcp` et une note d'intention, a monté
  [`germination_01`](films/germination_01.json) (21,6 s) ; un second, neuf, l'a repris d'après des notes de réalisateur :
  [`germination_02`](films/germination_02.json) (22,8 s). Les deux sont exportés en 1080p, 1 à 2 $ et 11 à 20 min chacun.
  - Ils se sont servis du graphe sans qu'on le demande, et ont corrigé leurs plans d'après les images rendues.
  - **Corrigé d'après leurs retours** : `start` et `continues` (le même spécimen passe d'un plan à l'autre), couches animées, `speed` sur un
    plan dont une couche est simulée, outil `guide` (les instructions du serveur étaient tronquées par le client), unités et valeurs
    par défaut, réponses réduites à ce qui a changé, alerte quand le cadrage saute à la coupe d'un plan qui continue, niveau du son
    par plan dans le rapport d'export.
  - **Les cinq demandes restées ouvertes sont faites** :
    - `open_x`, `open_y`, `open_pull` : l'endroit où s'ouvre une membrane, sur une couche ou une transition `noise`. À 0, la graine décide
      comme avant : les anciens films sont inchangés (`pblood golden` : 50 images sur 50 identiques).
    - `caption_at`, `caption_hold`, `caption_fade` : la légende vient et part quand on veut ; la barre d'échelle et le réticule ne bougent pas.
    - `preview_film` : un petit film sonore pour la personne et, pour l'agent, une bande d'images sur la courbe du mouvement, les sauts
      hors des coupes, les passages immobiles et le niveau du son. 25,5 s de film en 66 s sur une machine saturée.
    - Le studio joue la bande-son (touche M pour la couper), recalée au-delà de 45 ms d'écart. Mesuré sans la faire entendre : 14 ms au plus.
    - `pblood estimate`, `estimate_export`, et le temps restant dans `export_status`. Essayé sur trois exports 1080p, machine chargée :
      35 s pour 18 à 37 annoncées, 24 s pour 18 à 35, 20 s pour 20 à 23. L'écart suit la charge du moment ; à reprendre au calme.
      En H.264, le temps restant est trop optimiste au début : l'encodeur avale les premières images avant de freiner.
- [x] **Éditeur visuel** du graphe : onglet `graph` du studio (touche N), une bande par plan sous l'image en direct.
  - Tirer un fil, le débrancher, régler un nœud, le retirer ; ajouter d'un bouton une couche, un champ, une piste, un pilotage par
    le son, une légende, une transition ou un plan qui prolonge le précédent.
  - **Toujours un film** : un montage valide s'applique aussitôt et s'annule comme un réglage. Un câblage incomplet reste un brouillon,
    avec ce qui lui manque ; l'image montre le dernier film complet, et `⌘S` n'écrit jamais un brouillon.
  - Vérifié par 22 tests, dont un qui essaie chaque bouton sur chaque nœud, et par des scripts de souris, molette et clavier joués sans fenêtre.
    `pblood golden` : 36 images sur 36 identiques.
  - Lecture non ralentie par le graphe affiché (mesure sur machine chargée, à reprendre au calme).
  - **Limites** : les cartes sont placées automatiquement ; `titles` et `speed` se modifient dans le fichier ; les noms de nœuds sont
    renumérotés à chaque modification, et le JSON est réécrit dans son ordre canonique.

---

## Idées d’amélioration

Ordre conseillé : d’abord **la justesse des images**, puis **la lecture en boucle**, qui permettrait de régler un raccord en
quelques passages et de comparer deux variantes en mouvement. Les critères ci-dessous sont des cibles à vérifier.

### Justesse des images

- [x] **Caméra comptée dans les vitesses.** `g3` ne décrivait que le mouvement propre du spécimen, et `fern` et `physarum` y écrivaient
  zéro : un mouvement de caméra rapide restait net. Chaque image connaît maintenant la caméra de la précédente, son compris.
  - **Vérifié** en recalant la densité de l’image précédente avec `g3` (720p, `--strict`). Part de l’écart entre les deux images qui
    reste ; 1 : pas mieux que d’ignorer le mouvement.

    | Mouvement | Avant | Après |
    |---|---|---|
    | caméra (zoom, panoramique, rotation), `cells` | 1,00 | **0,01 à 0,18** |
    | caméra, `voronoi`, `vogel`, `fern`, `venation`, `physarum` | 1,00 à 1,06 | **0,002 à 0,07** |
    | caméra, `laminar` | 0,98 à 1,00 | **0,08 à 0,15** |
    | fougère qui se déroule, caméra fixe | 1,00 | **0,06** |
    | dérive de `cells` / `voronoi`, caméra fixe | 1,11 / 1,72 | **0,73 / 0,63** |

  - **Trouvé par cette mesure** : `cells` et `voronoi` annonçaient leur dérive à l’envers, et `venation` donnait à ses nervures immobiles
    le mouvement de leur halo (8,0 → 1,5, pour 0,1 px par image). Le flou décalait aussi l’image d’environ 7 % de sa longueur : il est centré.
  - Densité, normales et profondeur identiques bit à bit sur les 81 images de l’essai. `pblood golden` réenregistré : l’ancien moteur
    donnait encore les 66 images de référence, le nouveau en change 65.
  - **Coût** en 4K, trois passes alternées, machine chargée : sous le bruit de mesure.
  - Reste : sur une coupe, la vitesse est celle de l’image suivante ; `physarum` n’a que celle de la caméra ; le flou est borné à 24 px en
    1080p, donc deux clés de caméra posées à moins d’une image d’écart font une image filée.
- [x] **`pblood golden` étendu à la 4K et à l’EXR.** Aux 66 images en 1080p, inchangées, s’ajoutent 16 images en 4K (chaque générateur, mode et
  type de transition, les traînées, toutes les couches) et 3 images écrites en fichiers EXR avec leurs passes. Toutes sont rendues dans les deux sens.
  - Les images EXR sont aussi dans le jeu 1080p : si elles bougent seules, c’est la sortie linéaire ou l’écriture des fichiers.
  - **Vérifié** par deux erreurs volontaires dans une copie : halo élargi de 0,2 % en 4K seulement, deux canaux de la passe `velocity`
    échangés à l’écriture. Les 16 images 4K et les 3 EXR sont signalées, aucune des 66 autres.
  - **Durée**, machine très chargée : 101 s pour le 1080p, 339 s de plus pour la 4K, 5 s pour l’EXR. À reprendre au calme.
  - Non couvert : les fichiers EXR en 4K.

### Monter et comparer dans le studio

- [x] **Une vraie application.** Demandé : « je vois un film mais je ne vois pas d'éditeur procédural », puis « convertis ça en Blood avec Rune pour
  l'interface ». `studio/build.sh` fabrique `Procedural Blood.app`, qui s'ouvre sur la liste des films : en ouvrir un, le dupliquer, en commencer un.
  - **Partage** : toute la logique reste en Blood (ce qu'un geste modifie, l'annulation, le graphe, la lecture, les exports). [Rune](https://github.com/anomalyco/rune),
    en Rust, dessine la fenêtre et rapporte les gestes. Les deux se parlent en JSON, un objet par geste ; `--replay` rejoue les mêmes lignes.
    `pkg/ui` n'est plus utilisé. Rendus, exports et `pblood mcp` fonctionnent sans la bibliothèque de la fenêtre.
  - **Nouveau par rapport à l'ancien studio** : accueil avec vignettes, nouveau film, export depuis la fenêtre (H.264, HEVC, ProRes, HD ou 4K) pendant
    qu'on travaille, ajout, déplacement et retrait de plans, titres ajoutés et écrits sur place, question avant de perdre des modifications.
  - **Vérifié sur la vraie chaîne** (moteur, bibliothèque et surface d'image réunis, fenêtre pilotée hors écran) : `pulse_01` à 60 images par seconde,
    panneau ou graphe affiché ; film ouvert en 0,3 s ; export de 4 s de film en 1080p en 5 à 6 s, fichier relu ; un export arrêté laisse intact le précédent.
    L'application a été lancée depuis `/` comme par le Finder, dans le projet et hors du projet. `pblood golden` : 116 images sur 116 identiques.
  - **Trouvé en testant** : quitter coupait un export sans prévenir et laissait un fichier tronqué sous le nom définitif. Corrigé.
  - **Limites** : la première compilation de la fenêtre dure une dizaine de minutes et demande Rust ; l'application est signée localement, pas
    notariée ; les cartes du graphe restent placées automatiquement ; un fil se débranche en le choisissant, plus en tirant sa prise.
- [x] **Rejouer un raccord en boucle.** Touche `L` près d'une coupe, bande à tracer au-dessus de la timeline, ou `I` et `O` ; `C` copie les bornes
  pour `render --from … --to …`, que `view` accepte aussi. Le son est un extrait que le lecteur répète lui-même, sans trou.
  Les états (traînées, simulations) de l'entrée et des coupes comprises dans la boucle restent épinglés tant qu'elle existe.
  - **Vérifié** sur la deuxième transition de [`trail_01`](films/trail_01.json) : deux fois onze tours dans le studio, son à 19 ms au plus de
    l'image, recalé une fois sur machine très chargée. Au banc, sur `trail_01`, `wake_01` et `physarum_01`, toutes les images de quatre tours sont identiques, bit à bit, à
    celles du film lu depuis le début, avec un ou deux pas de calcul à l'entrée.
  - **Limite** : changer pendant la lecture ce qui fait une traînée la recalcule en entier au tour suivant ; la dernière image reste
    affichée pendant ce temps.
- [x] **Isoler une couche.** Dans le graphe, sur un générateur ou une fusion, `A` affiche ce spécimen seul et `E` le masque ; la même touche
  ramène tout. Il apparaît tel que sa fusion l'apporte (dosage, lumière, membrane). Ce qui est masqué reste calculé, simulation et traînée, et nourrit toujours les
  traînées des autres (`trail.of`). Le JSON, l'annulation, l'export et les captures n'en savent rien.
  - **Vérifié** sur [`layers_01`](films/layers_01.json) et [`wake_01`](films/wake_01.json), en 16 bits, en 720p : 24 images où une ou deux couches sont masquées, transitions
    comprises, sont identiques bit à bit à celles du même film monté sans elles. Au retour, 8 images sur 8 sont celles du film, sans un pas de calcul à refaire.
  - **Limite** : un plan à la fois ; ajouter ou retirer un plan ou une couche ramène tout.
- [x] **Comparer deux variantes en mouvement.** `pblood view --film F --shot N --compare 3,7` joue le film avec l'une des deux variantes de
  `pblood vary` ; `B` passe à l'autre sur la même image, son et caméra compris, `Y` garde celle qui est affichée. Une retouche s'applique aux deux.
  Rien n'est écrit dans le film avant `Y` puis Cmd+S. La variante cachée a son propre moteur, qui avance avec le film.
  - **Vérifié** : images enregistrées depuis le studio, en pause et en lecture, puis comparées au rendu du film que `--pick` écrit. `laminar` de
    [`launch_01`](films/launch_01.json) au début, au milieu, à la fin et après bascule en lecture, traînée de [`trail_01`](films/trail_01.json),
    [`physarum_01`](films/physarum_01.json) : toutes identiques, bit à bit.
  - **Mesuré** en 1080p, machine chargée : bascule en 29 à 93 ms sur `trail_01` ; pas d'image perdue de plus en lecture (281, 280 et 282 en 5 s,
    contre 272, 275 et 293 sans comparaison) ; environ 1 s de préparation si l'on joue dès l'ouverture ; 1 Gio de mémoire GPU pour les deux moteurs.
  - **Limite** : si la machine ne suit pas, la variante cachée prend du retard et la bascule attend qu'elle le rattrape.
- [x] **Copier la commande d'export.** `P` copie `pblood render` avec le film, la LUT et la boucle, et dit ce que le fichier ne contient pas encore.

### Explorer le spécimen

- [x] **Balayer la profondeur à temps arrêté.** `pblood focus --film F --frame N` tire d'une seule image une planche de mises au point, du premier plan (0) à
  l'arrière-plan (1), avec la part de matière nette à chacune ; celle du film est en ambre. Les agents ont le même outil, `focus_sheet`.
  - **Vérifié** : 30 cases sur 30 identiques, bit à bit, au film gardé à cette mise au point et rendu sur un moteur neuf, en 16 bits et en 720p. Trois images de
    [`layers_01`](films/layers_01.json) dont une en pleine transition, une de [`physarum_01`](films/physarum_01.json), deux de [`wake_01`](films/wake_01.json).
  - **Pas de simulation** : 161 à 372 pour la première case, 0 pour toutes les suivantes, et 0 pour revenir au film.
  - **Limite** : une traînée est recalculée à chaque case, car ce qui l'a laissée était vu à cette mise au point.
- [x] **Dessiner un front de croissance.** Dans le studio, `D` ou le crayon, puis un trait sur l'image : le spécimen pousse le long de cette courbe. C'est un champ
  de type `path`, dont les points sont gardés dans les coordonnées du spécimen. Il marche sur les huit générateurs et sur chaque couche, et se règle dans le panneau.
  - **Même branche** : sur une fougère en plein zoom, les tiges poussées sont exactement les mêmes qu'à zoom fixe, en 720p et en 4K (test). La courbe
    retient l'âge du spécimen dessiné (`pose`) : quand la fougère bouge, le front reste sur ses tiges.
  - **Même trajet** : sur les images, la pointe du front est au même endroit en 720p et en 4K, à 0,003 hauteur d'image près (0,025 sur une image où elle est floue).
  - **Rien d'autre n'a bougé** : l'ancien film de référence rend 116 images sur 116 identiques bit à bit. Un générateur sans front utilise un pipeline où ce code
    n'existe pas. Huit plans ont été ajoutés à la référence (132 images) ; ils allongent la musique, donc les plans pilotés par le son y ont changé.
  - **Reprise d'un export** après un trait retouché : seuls les plans qui montrent ce front sont refaits, et les 6 301 fichiers sont identiques à un export neuf.
  - **Coût** : environ 2 ms par image en 1080p et par front (0,1 ms sur la fougère), contre 11 ms à la première version.
  - **Limites** : un front cache une simulation, il ne la guide pas. Un seul front par spécimen peut être dessiné dans le studio (un film en accepte plusieurs).
    La vitesse et le rayon d'un front ne s'animent pas encore par images clés.

### Adapter le film à sa diffusion

- [x] **Formats vertical et carré.** `--shape tall` ou `square` tourne la taille d'un préréglage ; dans le studio, `W` ou les boutons à côté du titre
  passent de 16:9 à 1:1 et 9:16. Les textes sont écrits plus petit et ramenés dans l'image s'il le faut, la barre d'échelle monte au-dessus de la légende
  quand elles ne tiennent pas côte à côte, et raccourcit si elle dépasse. En 9:16, le bas (18 %) reste libre pour les applications. Un plan se
  recadre pour un seul format avec `tall_zoom`, `tall_x`, `tall_y` et `square_*`. Ce qui reste illisible est signalé à l'export.
  - **Défaut corrigé** : la grille des simulations suivait la forme de l'image, et un autre organisme poussait en vertical. Contre le milieu de l'image large, sur
    [`physarum_01`](films/physarum_01.json) : 6,1 dB avant, 40,5 dB après (le grain et la frange de couleur diffèrent).
  - **Vérifié** : les 85 images de référence en 16:9 sont identiques bit à bit. Dans les dix films et la référence, en 9:16, 1:1 et 4:5, aucun texte ne sort ni
    n'en recouvre un autre, contrôlés tous les quarts de seconde. Une image prise dans le studio après un changement de format est celle de l'export, traînées et variantes comprises.
  - **Limites** : les textes n'ont pas de place propre à un format ; deux titres côte à côte peuvent se toucher en 9:16, c'est alors signalé.
- [x] **Une musique propre à chaque film.** `"score": { "tempo": 72, "key": "Em", "seed": 9 }` règle le tempo (40 à 200), la tonalité (24, majeures et
  mineures) et les notes de la bande-son `synth`. Mêmes réglages sur le nœud `soundtrack` du graphe, et par MCP. Dans le studio, `T` pose les coupes sur les
  temps et les y garde : la durée d'un plan va alors de temps en temps. La frise montre les temps, et une marque verte quand une coupe tombe juste. Outil MCP : `cuts_on_beats`.
  - **Constaté** : [`pulse_01`](films/pulse_01.json) et [`trail_01`](films/trail_01.json) avaient le même son, à l'octet près. Ces deux films et
    [`wake_01`](films/wake_01.json) ont maintenant leur musique et leurs coupes sur les temps ; les autres n'ont pas bougé.
  - **Vérifié** : sans `score`, les sept bandes-son existantes sont identiques à l'octet près, et un test en garde l'empreinte. À 24, 30 et 60 images/s et à cinq tempos, chaque
    coupe tombe à moins d'une demi-image du temps. Un tempo tourné puis remis retrouve les mêmes coupes.
  - **Limites** : le rythme et les timbres restent les mêmes d'un film à l'autre ; un fichier son n'a pas de temps connus, l'aimant ne le suit pas.

### Un générique fait de gels

- [x] **Un générique à la manière de l'électrophorèse.** Demandé d'après le générique d'une série (gels d'ADN filmés comme sur pellicule). Nouveau générateur `gel` à six motifs, deux
  colorants et leur décalage ; mode `fluorescence`, où seuls les colorants éclairent ; halo étiré (`hal_streak`) ; titres en `serif` ou `mono`, ou faits de lumière
  dans la scène, en bandes qui migrent jusqu'à leur place. Film : [`dna_01`](films/dna_01.json), 52 s en 2,39:1, avec son propre titre et sa propre musique.
  - **Vérifié** : avec l'ancien film de référence, les 85 images sont identiques bit à bit. Il a reçu six plans (gels, fluorescence, titre de lumière) et compte maintenant 116 images ;
    ses plans menés par le son ont changé, car la bande-son dépend de la durée. Trois retouches du film (graine, titre de lumière, coupe déplacée) reprises en EXR sont identiques à un export
    neuf : 4 680 fichiers. Les coupes tombent sur les temps. Images et mouvements contrôlés à l'œil.
  - **Limites** : le gel est dessiné d'après l'aspect d'une plaque, ce n'est pas une simulation de la migration. Les titres du générique vont mieux en 2,39:1 qu'en vertical. Dans le studio, `face`,
    `light` et `bands` se règlent dans le fichier.

### Préparer et reprendre un export

- [x] **Voir ce qu’une retouche oblige à recalculer.** `render --resume --plan` donne les plages à refaire et pourquoi : spécimen, caméra, optique,
  traînée, transition, son, textes, grain. `--resume` affiche ce plan, puis ne calcule que ces images. Une image est reconnue à tout ce dont elle est tirée, d'où que cela
  vienne dans le film : les transitions, `continues` et le son comptent sans règle à part ([`export/redo.blood`](export/redo.blood)).
  - **Constaté** : `--resume` refusait tout le travail dès que le film changeait. Les EXR sortent avant les légendes, la LUT et le grain : ces retouches n'en refont aucune. Une coupe
    déplacée décale les images suivantes sans les changer : elles sont renommées, sans être recalculées.
  - **Vérifié** : huit retouches sur quatre films, toutes les passes comparées à un export neuf (240×136, 12 images/s) : environ 10 000 fichiers, aucun différent.

    | Images épargnées | Légende | Graine | Coupe déplacée |
    |---|---|---|---|
    | [`launch_01`](films/launch_01.json) | 306 sur 306 | 243 sur 306 | 178 sur 312 |
    | [`germination_02`](films/germination_02.json) | | 154 sur 275 | 98 sur 281 |
    | [`wake_01`](films/wake_01.json) | | | 55 sur 268 |
    | [`physarum_01`](films/physarum_01.json) | | 72 sur 108 | 72 sur 114 |

  - **Limites** : PNG16 et EXR seulement, une vidéo se refait en entier. En PNG16, le grain suit le numéro de l'image : une coupe déplacée refait la suite. Dans `wake_01`, les
    traînées écoutent la bande-son, écrite d'après les coupes : en déplacer une refait presque tout.
- [x] **Emporter un film avec ses sources.** Rassembler dans un dossier le JSON, les LUT et le son externe, avec leurs
  empreintes et la version du moteur. Déplacer le dossier, rendre sans accès aux originaux sur la même machine et comparer
  les images et le son décodé. Retirer ensuite une LUT et vérifier que le contrôle la nomme avant la première image.
  - `pblood pack` écrit `film.json`, `sources/` et `sources.json`. `pblood check` contrôle un film sans rien dessiner. Toutes les commandes et le studio prennent le dossier
    à la place d'un film ; le studio a un bouton `Pack with sources`.
  - **Vérifié** : film de 3 s à 60 images/s, avec deux LUT de même nom à la casse près et un WAV. Dossier déplacé, originaux rendus illisibles, rendu depuis un autre
    répertoire : les 180 PNG 16 bits sont identiques à l'octet près, comme l'image et le son décodés en FFV1 et en HEVC. Une LUT retirée ou modifiée est nommée, et aucun
    fichier n'est écrit. Les 132 images de référence n'ont pas bougé.
  - **Limites** : le moteur et les polices des titres ne sont pas dans le dossier. Avec une autre version du moteur, un autre macOS ou un autre GPU, le film est rendu et une
    note prévient que les images peuvent changer. Jamais essayé sur une autre machine.

---

## 6. M7 (à l'étude) : satellite JEPA, optionnel

C'est la « phase 5 » de la proposition d'origine. Ses phases 0 à 4 sont couvertes par les jalons M1 à M5, déjà livrés : la piste
passe donc **après M6**. Priorité basse : si le Go/No-Go échoue, M7 est abandonné et rien d'autre ne change.

**Règle.** Un modèle neuronal n'entre que s'il bat une approche classique, mesures à l'appui. Le projet qui inspire cette piste,
[keepsakes](https://github.com/gokayfem/keepsakes), publie lui-même un résultat négatif : 0,388 % d'erreur d'image moyenne avec JEPA
contre 0,364 % pour la physique seule, qui fait mieux dans les six cas.

### Frontière avec le cœur

| Cœur (`pblood`, Blood + Metal) | Satellite (`satellite/jepa/`, Python) |
|---|---|
| Rend les images et valide les films | Lit des images, des vidéos et du JSON déjà écrits par `pblood` |
| Ne connaît ni modèle, ni embedding, ni Python | Propose des presets ou des remarques, en JSON |
| Compile, se teste et exporte sans le satellite | N'écrit jamais dans `films/` : tout changement passe par `pblood mcp`, qui valide |

- **Le satellite a sa propre CLI et son propre serveur MCP.** `pblood mcp` fait partie du binaire natif : lui faire appeler le
  satellite y créerait la dépendance qu'on veut éviter. L'agent se connecte aux deux serveurs.
- Rien dans `package.blood`, aucun poids de modèle dans le dépôt, réseau utilisé seulement pour l'installation.
- Le satellite ne tourne ni pendant un export ni pendant `pblood suite` : il partage le GPU et la mémoire.
- Core ML n'est envisagé qu'après un Go, si le prototype Python est trop lent.
- Supprimer `satellite/` doit laisser tous les tests et toutes les images identiques.

### Modèles

| Modèle | Paramètres | Licence | Décision |
|---|---|---|---|
| I-JEPA ViT-H/14 | 631 M | CC BY-NC 4.0, dépôt archivé | essai interne seulement : **pas d'usage commercial** |
| V-JEPA 2.1 ViT-B/16 | 80 M | MIT pour l'essentiel du dépôt | **candidat principal** ; licence des poids et usage sur image fixe à confirmer |
| DINOv2 ViT-S/14 | 22 M | Apache 2.0 | témoin neuronal : s'il fait aussi bien, il est préféré à JEPA |

Aucun de ces modèles ne comprend le texte. « Plus organique » demande des exemples choisis par l'utilisateur ; « moins dense » est
déjà le paramètre `density` et n'a pas besoin de modèle.

### Conditions d'entrée

- [ ] Réserves de M5 levées, et `pblood mcp` essayé par un véritable agent (§ 5).
- [x] **Grille de variations** : N variantes d'un plan, à graines et réglages tirés dans des bornes, chacune avec ses tags et son
  JSON (`pblood vary`, outil MCP `vary_shot`). C'est l'approche classique à battre, et elle est utile même sans M7. Les tags viennent
  des réglages, pas de l'image ; chaque grille part d'un plan, il n'y a pas encore de bibliothèque de presets.
- [x] **Descripteurs classiques** : densité moyenne, taille des formes, orientation, spectre et couleur, tirés du G-buffer et de
  l'image finale (`pblood vary --sort`, `--like`). Entre 16 réglages d'un même générateur, l'image de mêmes réglages et d'une autre
  graine sort première 62 fois sur 100 (hasard : 6), dans les trois premières 82 fois (hasard : 19) ; point faible, Laminar (19 et 28).
  C'est la référence à battre. Elle ne dit rien encore de l'accord avec l'œil : c'est le rôle des 200 triplets ci-dessous.

### Essai A : carte visuelle des presets

Environ 500 variantes, réparties sur les six générateurs et rendues avec la même optique et la même LUT, pour que le modèle ne
classe pas les couleurs à la place des formes. Quatre méthodes : grille aléatoire + tags, descripteurs classiques, DINOv2, JEPA.

1. **Filtre sans interface.** 200 triplets jugés par l'utilisateur (« A ressemble-t-il plus à B ou à C ? »). Si JEPA ne dépasse
   pas les descripteurs classiques d'au moins 5 points d'accord, l'essai s'arrête ici.
   La page est prête (`pblood triplets`, sept générateurs, 504 variantes en fond noir) ; il reste à la remplir. Avec 200 réponses,
   chaque pourcentage est connu à environ 6 points près : l'écart entre deux méthodes devra se lire sur les triplets où elles divergent.
2. **Test d'usage.** 20 recherches par méthode restante, grille aléatoire + tags toujours comprise, ordre tiré au sort : retrouver
   un preset qui correspond à une image de référence, en trois minutes au plus.

| Critère (cibles, rien n'est mesuré) | Go | No-Go |
|---|---|---|
| Temps médian pour trouver | au moins 25 % de moins que **la meilleure** méthode classique, intervalle à 95 % sans zéro | sinon |
| Recherches réussies | au moins autant que cette méthode | moins |
| Face à DINOv2 | nettement meilleur | égal ou moins bon : DINOv2 est retenu s'il passe les autres critères |
| Réponse à une requête, index prêt | ≤ 100 ms | au-delà |

### Essai B : critique temporel

Indépendant de A. Le moteur écrit déjà les vitesses de chaque image (`g3`) : les adversaires classiques sont l'écart entre une image
et la précédente recalée par `g3`, le scintillement de luminance et les à-coups de vitesse. `verify` reste seul juge du déterminisme.

Corpus : des plans sains, coupes et transitions voulues comprises, et les mêmes avec des défauts injectés (image répétée, saut,
scintillement, changement de graine, simulation relancée). Les seuils sont réglés sur une moitié, le résultat est lu sur l'autre.

| Critère (cibles, rien n'est mesuré) | Go | No-Go |
|---|---|---|
| Défauts détectés, à 5 % de fausses alertes | au moins 10 points de plus que les mesures classiques | sinon |
| Accord avec l'utilisateur sur 50 paires de plans | meilleur que les mesures classiques | sinon |
| Coût | moins que la durée du rendu 1080p du plan | au-delà |

Même après un Go, le critique **conseille sans jamais bloquer un export** : un agent qui chercherait à maximiser sa note
pourrait finir par produire des plans lisses et ternes.

En cas de No-Go, les résultats sont notés ici et le satellite est supprimé ; la grille et les mesures classiques restent.

---

## 7. Principes qui ne changent pas

1. **Blood décide, Metal exécute.** Les structures GPU sont générées depuis Blood pour le shader *et* pour le moteur ; un
   en-tête périmé est refusé au démarrage.
2. **`t = frame / fps`.** `compose` est pure. Les simulations se rejouent depuis un checkpoint (huit au plus, serrés près de la tête de lecture ; le studio
   en garde 16 de plus, répartis sur le film).
3. **On n'anime pas ce qui définit une simulation.** `density`, `scale` et `wobble` sont refusés sur `laminar`,
   `venation` et `physarum`, car chaque image rejouerait tout depuis zéro.
4. **`--strict` par défaut** pour tout export.
5. **Validation locale**, sans CI distante : `blood check`, `blood test`, `blood lint`, `pblood golden`, puis `render --verify`.
6. **Aucune dépendance neuronale dans le cœur.** Un modèle vit dans un satellite que l'on peut supprimer sans rien changer (§ 6).

## 8. Historique des mesures publiées

| Jalon | 1080p `--strict` | 4K | Export de 720 images 1080p |
|---|---|---|---|
| M1 | 12,9 ms GPU | 52,4 ms | 60,8 s (PNG16) |
| M2 | 10,2 ms GPU | 44,7 ms | 10,1 s (ProRes 4444), 9,0 s (HEVC) |
| M3 | 10,9 ms GPU (`specimen_02_all6`) | non mesuré | non mesuré |
| M4 | 20,5 ms GPU (`launch_01`, machine chargée) | 73,2 ms | non mesuré |
| M5 | 4,9 à 8,5 ms par générateur (meilleures passes, machine chargée) | 41,7 ms (médiane du master) | non mesuré |

Les films diffèrent d'un jalon à l'autre : ces lignes ne se comparent pas directement.
