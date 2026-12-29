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
| M6 | Lever les réserves de M5, studio interactif, puis graphe nodal | **en cours** : budgets 4K, studio et graphe typé faits (voir § 5) |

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
- [x] **Studio léger** (`pkg/ui`). Curseurs en direct sur le plan courant, clés d'animation, bande de timeline (plans,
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
- [ ] **Limites du graphe.** Un `feedback` libre (réinjecter n'importe quelle couche) est refusé : il lui faudrait ses propres
  checkpoints, sinon une image dépendrait de l'ordre de lecture. D'une couche, on anime `amount`, `soft` et `plane`,
  mais ni la lumière ni le spécimen, et rien n'y est piloté par le son. Les noms de nœuds ne sont pas conservés dans le film.
- [x] **Un vrai agent au montage.** Claude Opus 5.6, avec les seuls outils de `pblood mcp` et une note d'intention, a monté
  [`germination_01`](films/germination_01.json) (21,6 s) ; un second, neuf, l'a repris d'après des notes de réalisateur :
  [`germination_02`](films/germination_02.json) (22,8 s). Les deux sont exportés en 1080p, 1 à 2 $ et 11 à 20 min chacun.
  - Ils se sont servis du graphe sans qu'on le demande, et ont corrigé leurs plans d'après les images rendues.
  - **Corrigé d'après leurs retours** : `start` et `continues` (le même spécimen passe d'un plan à l'autre), couches animées, `speed` sur un
    plan dont une couche est simulée, outil `guide` (les instructions du serveur étaient tronquées par le client), unités et valeurs
    par défaut, réponses réduites à ce qui a changé, alerte quand le cadrage saute à la coupe d'un plan qui continue, niveau du son
    par plan dans le rapport d'export.
  - **Reste ouvert** : choisir l'endroit où s'ouvre une membrane, durée et fondu des légendes, un aperçu animé, écouter le son,
    une estimation de la durée d'un export.
- [ ] **Éditeur visuel** du graphe, seulement une fois le format éprouvé par le MCP.

---

## 6. Principes qui ne changent pas

1. **Blood décide, Metal exécute.** Les structures GPU sont générées depuis Blood pour le shader *et* pour le moteur ; un
   en-tête périmé est refusé au démarrage.
2. **`t = frame / fps`.** `compose` est pure. Les simulations se rejouent depuis un checkpoint, tous les 30 pas.
3. **On n'anime pas ce qui définit une simulation.** `density`, `scale` et `wobble` sont refusés sur `laminar`,
   `venation` et `physarum`, car chaque image rejouerait tout depuis zéro.
4. **`--strict` par défaut** pour tout export.
5. **Validation locale**, sans CI distante : `blood check`, `blood test`, `blood lint`, puis `render --verify`.

## 7. Historique des mesures publiées

| Jalon | 1080p `--strict` | 4K | Export de 720 images 1080p |
|---|---|---|---|
| M1 | 12,9 ms GPU | 52,4 ms | 60,8 s (PNG16) |
| M2 | 10,2 ms GPU | 44,7 ms | 10,1 s (ProRes 4444), 9,0 s (HEVC) |
| M3 | 10,9 ms GPU (`specimen_02_all6`) | non mesuré | non mesuré |
| M4 | 20,5 ms GPU (`launch_01`, machine chargée) | 73,2 ms | non mesuré |
| M5 | 4,9 à 8,5 ms par générateur (meilleures passes, machine chargée) | 41,7 ms (médiane du master) | non mesuré |

Les films diffèrent d'un jalon à l'autre : ces lignes ne se comparent pas directement.
