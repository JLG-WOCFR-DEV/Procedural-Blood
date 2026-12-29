# Procedural-Blood — Roadmap d'architecture et d'exécution

Moteur natif d'animations procédurales et de **films de lancement**, écrit en **Blood** (`anomalyco/blood`,
toolchain `0.0.26`) sur **Mac mini M4 (Apple Silicon / Metal)**.

- **Direction artistique** : films procéduraux organiques façon microscopie optique et pellicule scientifique
  (contraste de phase, fond noir, DIC, macro DoF, halation argentique, grain *blue noise*, LUT monochrome pétrole/émeraude).
- **ADN logiciel** :
  - **TiXL** : rendu GPU temps réel + timeline de film pilotée par courbes.
  - **TouchDesigner** : pipeline HDR unifié, feedback ping-pong, optique temps réel.
  - **Cavalry** : champs spatiaux (*falloffs*), ressorts, comportements paramétriques, seeds par instance.
  - **Houdini** : morphogenèse procédurale strictement découplée du rendu optique.
  - **Motion Canvas / Remotion** : horloge déterministe `t = frame / fps` en nanosecondes entières, jamais `performance.now()`.

Légende : **[x]** livré et mesuré · **[~]** base livrée, à durcir / compléter · **[ ]** à faire

---

## 1. État actuel (Jalon M1) & audit technique

Le jalon M1 (`d0a2725`) prouve la chaîne complète Blood → Metal → `pkg/ui` → export PNG16 déterministe
avec 18 tests verts et 0 avertissement `blood lint`. L'audit du code et des rendus (`docs/contact_sheet.jpg`,
`docs/viewer.jpg`) fait toutefois ressortir **7 points de dette technique** à traiter avant de passer à 6 générateurs :

| Point audité | Constat dans M1 | Action ciblée |
|---|---|---|
| **Déterminisme vs fast-math** | `native/pb_engine.m` compile avec `MTLMathModeFast` alors que le commentaire indique « no fast-math ». | Séparer deux modes explicites : `--strict` (`MTLMathModeSafe`, export master) et interactif (`MTLMathModeFast` optionnel), en optimisant les shaders pour tenir le budget temps réel même en `Safe`. |
| **Soumission GPU synchrone** | 5 `MTLCommandBuffer` distincts par frame + `waitUntilCompleted` bloquant uniquement pour lire `GPUStartTime`/`GPUEndTime`. | Regrouper en **1 seul `MTLCommandBuffer`** + `MTLCounterSampleBuffer` (timestamps GPU natifs) + ring asynchrone pour la fenêtre et l'export. |
| **Coût de `gen_cells`** | 9,1 ms en 1080p / 35,3 ms en 4K : chaque pixel teste 4 couches × 9 voisins + jusqu'à 64 cellules héros. | **Tile culling 16×16** en compute (binning spatial des cellules par tuile) + profondeur continue (sortir des 4 tranches rigides) → cible **< 2 ms** en 1080p / **< 8 ms** en 4K. |
| **Artefacts optiques** | `optics` calcule le passe-bas de phase sur 16 taps discrets (anneaux concentriques pointillés visibles dans `viewer.jpg`) ; DarkField sature en disques blancs plats ; DoF 40 taps plein format sans séparation *near/far* devient sous-échantillonné en 4K (CoC 44 px). | Introduire une **pyramide de mipmaps / Kawase** (1/2 → 1/16) partagée entre halo de phase, passe-haut DarkField, halation multi-échelle et **DoF bi-champ (near/far) demi-résolution** avec *roll-off* HDR avant bokeh. |
| **Plan `g3` (vélocité) inutilisé** | `g3` (`rg16f`, 16 Mo en 4K) est alloué et rempli à chaque frame, mais aucune passe ne le lit. | Brancher un **flou de mouvement vectoriel** (tile-max velocity + reconstruction) et/ou le cumul *shutter* (`timeline.ShutterKernel`). |
| **Graphe Metal codé en dur** | `pb_engine.m` code en dur `gen[2]` et `gen_kind == 1`. | Passer à un **registre de générateurs & graphe de passes piloté par Blood** (supportant N générateurs, buffers de géométrie, textures ping-pong et G-buffer B pour transitions). |
| **Goulot d'export & dépendances** | Export PNG16 CPU = 45 ms/frame et **7,5 Go** pour 12 s ; `gpu`, `shader`, `ffv1` déclarés dans `package.blood` sans usage. | Pipe FFmpeg direct (`ProRes 4444` / `HEVC 10-bit` / `H.264`) avec readback GPU double-bufférisé ; nettoyer `package.blood` et exploiter les vrais paquets Blood 0.0.26 (`watch`, `graph`, `cache`, `audio`, `verify`, `mcp`, `svg`, `math`). |

---

## 2. Architecture cible (Blood 0.0.26 + Metal)

### Contrat de séparation des responsabilités
- **Blood décide tout** : horloge, timeline, transitions, morphogenèse (paramétrique ou simulée par étapes déterministes), champs façon Cavalry, génération/chargement des LUT `.cube`, audio FFT hors-ligne, description déclarative de film (`film.json`), export et serveur MCP.
- **Metal exécute le graphe de passes** (`native/pb_engine.m` + `shaders/*.metal`) : compilation dynamique avec en-tête généré par `abi.Metal`, gestion des ressources (G-Buffer A/B, pyramide, buffers d'instances/graphes, ping-pong), profiling `MTLCounterSampleBuffer`, présentation zero-copy dans `pkg/ui` et readback asynchrone.

### Cartographie des paquets Blood 0.0.26 réellement exploités
| Domaine | Paquets Blood 0.0.26 | Rôle dans Procedural-Blood |
|---|---|---|
| Temps & animation | `timeline`, `motion`, `noise`, `math` | Horloge entière ns, `ShotWindow`, `ShutterKernel`, ressorts/courbes, wiggle/fBm, algèbre 2D/3D |
| Optique & couleur | `color`, `image`, `svg` | LUT `.cube` 33³, espaces couleur, PNG16, incrustations vectorielles scientifiques (réticules, échelle `µm`, titres) |
| Simulation & graphe | `graph`, `cache`, `watch` | Space Colonization / L-system / DAG nodal, cache LRU de checkpoints GPU/CPU, hot-reload live |
| Audio & export | `audio`, `ffv1`, `std.sys` | Analyse FFT déterministe / synthèse sonore, flux sans perte FFV1, pipe FFmpeg `spawn_io` |
| UI & agents | `ui`, `ui.app`, `ui.desktop`, `mcp`, `mcp.stdio` | Viewer natif Metal, sélecteurs fichiers, serveur MCP stdio agent-native |
| Qualité | `verify` | Tests de propriétés (invariants timeline, déterminisme du scrub, acyclicité du DAG) |

> **Hygiène** : retirer les dépendances non utilisées (`gpu`, `shader`) tant qu'elles ne sont pas activement câblées, ou les isoler dans un module de test si besoin.

---

## 3. Roadmap détaillée (Phases 0 à 5)

### Phase 0 — Socle déterministe, contrat G-Buffer & moteur Metal durci

- [x] Workspace Blood propre (`blood check` / `blood test` / `blood lint` verts) et dépôt Git.
- [x] Horloge déterministe `pblood.clock.Clock { frame, fps, seed }` sur `pkg/timeline` (`frame_to_ns`, timecode `MM:SS:FF`).
- [x] **Contrat GPU source unique** (`core/contract.blood`, `@derive(abi.Metal, abi.C)` → `shaders/generated/contract.h`).
- [x] G-Buffer HDR unifié `pblood.contract.Plane` :
  - `g0` (`rgba16f`) : teinte d'absorbance prémultipliée + densité
  - `g1` (`rgba16f`) : normale vue (`xyz`) + différence de marche optique OPD (`w`)
  - `g2` (`rgba16f`) : profondeur linéaire `[0,1]`, CoC signé (px), émission HDR, identifiant de matériau/surface
  - `g3` (`rg16f`) : vélocité écran (px/frame)
- [x] Fenêtre native Metal `pkg/ui` zero-copy (`blood_mac_set_external_texture`), scrub frame par frame, HUD temps GPU/RAM.
- [x] Vérification de déterminisme (`render --verify` en ordre inverse + cross-process BLAKE3).
- [x] **Durcissement Phase 0 (M2/M3)** :
  - [x] Exécution unifiée sur **1 `MTLCommandBuffer`** + `MTLCounterSampleBuffer` (suppression du stall synchrone inter-passes).
  - [x] Double-buffering / ring asynchrone pour l'export (`render_async` + `readback_rgb48_wait`).
  - [x] Modes de précision explicites : `--strict` (`MTLMathModeSafe`, défaut partout) vs `--fast` (`MTLMathModeFast`).
  - [x] Fichier de film déclaratif (`films/specimen_01.json`, `films/specimen_02_all6.json`, `@derive(std.Json)`) + **hot-reload automatique** (shaders `.metal`, film `.json`, LUT `.cube`) sans fermer la fenêtre, avec swap atomique des pipelines.
  - [x] Vues d'inspection G-Buffer dans le viewer (`F1` final, `F2` `g0` densité, `F3` `g1` normales/OPD, `F4` `g2` depth/CoC, `F5` `g3` vélocité, `F6` false-color / clipping).
  - [x] Registre multi-générateurs (6 générateurs + buffers `CellInst`/`SegInst`) + allocation paresseuse des textures ping-pong et du cache LRU 8 slots pour la Classe B ; G-Buffer B pour transitions à venir en M4.

**Critères de sortie Phase 0** :
- Hot-reload shader/film < 150 ms sans fermer la fenêtre.
- 0 fuite mémoire sur une boucle de 3 600 frames (RSS et `gpu_allocated` stables à ±2 %).
- Parité géométrique et optique vérifiée entre 720p, 1080p et 4K.

---

### Phase 1 — Chaîne optique Microscope & Cinéma (qualité pellicule scientifique)

- [x] Modes de base : **Brightfield** (Beer-Lambert), **Phase Contrast** (Zernike positif), **Dark Field** (gradient OPD + passe-haut).
- [x] **Macro DoF / Bokeh** avec *rack focus* animé (`pkg/motion` `curve_window`).
- [x] **Halation** douce quart-résolution, courbe filmique ACES, contraste, vignettage.
- [x] **Grain Blue Noise déterministe** (tuile 64×64 void-and-cluster générée en Blood + offset R2 par frame).
- [x] **LUT 3D 33³ pétrole/émeraude** construite avec `pkg/color`, exportée `.cube` et vérifiée par round-trip.
- [~] **Refonte optique v2 (qualité cinéma)** :
  - [x] **Pyramide multi-échelle partagée** (`opd_down` + blur séparable 1/4, Karis anti-firefly, halation 2 octaves 1/4 + 1/8) : suppression totale des anneaux pointillés en Phase Contrast et *soft highlight roll-off* HDR en Dark Field.
  - [x] **DoF bi-champ (*near* / *far*) demi-résolution** avec débordement avant-plan, bokeh « œil de chat » (*cat-eye*) en bord de champ et boucle partagée 28 taps.
  - [x] **Mode DIC (Nomarski)** (cisaillement directionnel d'OPD) ; éclairage oblique à venir.
  - [x] **Flou de mouvement vectoriel** exploitant `g3` (vélocité).
  - [x] **Aberration chromatique radiale** subtile et chargement de **LUT `.cube` externe** (`--lut` / champ `lut` du film JSON).
  - [ ] Crossfade entre deux LUTs sur les coupes et **incrustations scientifiques / titres** (`pkg/svg` : barre `10 µm`, réticule, cartons de lancement).

**Critères de sortie Phase 1** :
- Chaîne optique complète (`optics + pyramid + dof + motion_blur + halation + finish`) **≤ 3,5 ms** en 1080p et **≤ 12 ms** en 4K sur M4.
- Aucun artefact d'anneau discret en Phase Contrast ni de clipping plat en Dark Field sur le film de référence.

---

### Phase 2 — Les 6 générateurs organiques (paramétriques & morphogenèse checkpointée)

Architecture en deux classes claires (ADN Houdini) pour garantir un scrub exact partout :
- **Classe A — Paramétriques purs ($O(1)$ par frame)** : évalués directement à `t` sans état persistant (`Cells`, `Voronoi 3D`, `Vogel`, `Fern`).
- **Classe B — Morphogenèse itérative déterministe** : pas fixe `dt`, **checkpoints déterministes tous les $K$ frames** stockés dans un cache LRU borné (`pkg/cache`, GPU textures ou états Blood), rejoués depuis le dernier checkpoint ≤ `frame` pour un scrub exact et un `--verify` bit-exact (`Laminar Curl`, `Venation / Physarum`).

1. [x] **Cellules / membranes translucides** (Classe A)
   - *Livré (v2)* : binning spatial 16×16 en mémoire *threadgroup*, profondeur continue par cellule, membranes double paroi (bicouche lipidique), noyaux + stippling, cellules héros avec mitose ressort en Blood (`gen/cells.blood`). **5,69 ms `gen` / 9,01 ms total** (106,3 fps strict 1080p).
2. [x] **Flux laminaires et rubans** (Classe B)
   - *Livré* : advection *curl noise* 2D à divergence nulle + backtrace semi-Lagrangien RK2 + feedback ping-pong HDR (`rgba16f`) + micro-filaments analytiques 4K.
   - Checkpoints GPU tous les 30 frames dans un cache LRU 8 slots (alloué paresseusement, plafonné à 1080p) → **3,82 ms `gen` / 9,81 ms total** (98,2 fps séquentiel) et `--verify` ordre inverse **bit-exact** !
3. [x] **Maillage cellulaire 3D** (Classe A)
   - *Livré (v2 3D)* : véritable **Voronoi 3D volumétrique** (`F2 - F1` + normale bissectrice analytique `normalize(r2 - r1)` en une seule passe) sur 3 tranches trabéculaires avec parallaxe réelle, transmittance Beer-Lambert et éclairage rasant **GGX** → **11,85 ms `gen` / 15,22 ms total** (64,1 fps strict 1080p).
4. [x] **Phyllotaxie de Vogel → tourbillon double spirale** (Classe A)
   - *Livré* : angle d'or ($137{,}507764^\circ$) évalué en **$O(1)$ sans couture** par inversion de Jacobien 2×2 sur base de Fibonacci `(fa, fb)` + morphing continu vers spirales logarithmiques contra-rotatives (13/21) et dôme de profondeur méristématique → **1,20 ms `gen` / 4,53 ms total** (**204,0 fps** strict 1080p !).
5. [x] **Crosse de fougère fractale** (Classe A)
   - *Livré* : morphogenèse Blood (`gen/fern.blood`) en **spirale d'Euler / clothoïde** déroulée + pennes L-system secondaires + **trichomes** rétro-éclairés, rendus en GPU par capsules binnées en tuiles 16×16 → **2,02 ms `gen` / 5,40 ms total** (**173,1 fps** strict 1080p !).
6. [x] **Nervation de feuille (*Space Colonization*, Runions 2005) → croissance ramifiée lumineuse (*Physarum* / DLA)** (Classe B)
   - *Livré* : croissance vasculaire déterministe en Blood (`gen/venation.blood`, attracteurs auxine + **loi de Murray** $r_p^3 = \sum r_c^3$) couplée à un champ de phéromone/bioluminescence **Physarum / DLA** en compute Metal tuilé 16×16 avec checkpoints LRU 30 frames → **4,37 ms `gen` / 9,31 ms total** (83,7 fps strict 1080p) et `--verify` ordre inverse **bit-exact** !

**Critères de sortie Phase 2** :
- Chacun des 6 générateurs passe `render --verify` (y compris les générateurs Classe B avec sauts arrière/aléatoires).
- Budget GPU par générateur en 1080p **≤ 6 ms** (≤ 10 ms au total avec chaîne optique → **60 fps réels** en 1080p ; **≤ 33 ms / 30 fps** en 4K).

---

### Phase 3 — Timeline multi-plans, transitions, champs & audio-réactivité

- [x] `pblood.shots.Film` : découpage sur `timeline.ShotWindow`, curseur de plan, surcharges par plan, caméra *push-in* + `noise.wiggle`.
- [ ] **Timeline avancée & format déclaratif** :
  - Sérialisation JSON complète (`Film`, `Shot`, `Transition`, `Track`, `Keyframes` avec courbes de Bézier / `pkg/motion` / `timeline.TimeRamp` pour ralenti/accéléré *speed-ramp*).
  - Pistes d'animation nommées permettant de piloter n'importe quel paramètre optique ou générateur sans recompiler Blood.
- [ ] **Transitions natives dans l'espace G-Buffer** (avant la chaîne optique !) :
  - Évaluation simultanée `G-Buffer A` et `G-Buffer B` uniquement pendant la fenêtre de transition, puis passe `gbuffer_blend` :
    - *Depth mask* (révélation guidée par la carte de profondeur) ;
    - *Noise dissolve* organique (seuil fBm / Voronoi sur l'OPD) ;
    - *Focus-whip transition* (défocalisation maximale partagée masquant la bascule) ;
    - *Particle / attribute transfer* (les centroïdes du générateur A deviennent les graines du générateur B, ex. cellules → primordia de Vogel).
- [ ] **Champs façon Cavalry** (`core/fields.blood` + buffer GPU) :
  - *Falloffs* composables (radial, linéaire, onde, bruit, plan focal) appliqués aux instances (échelle, opacité, décalage temporel *stagger*, ressorts `motion.Spring`, seeds déterministes).
- [ ] **Audio-réactivité FFT déterministe** :
  - Chargement WAV/FLAC hors-ligne (`pkg/audio`, `pkg/flac`), fenêtre Hann centrée exactement sur `clock.t_ns()` (zéro dérive, scrub exact), extraction de bandes (sub, bass, mid, high) + détection d'*onsets* lissés en courbe déterministe.
  - Option de synchronisation / muxing de la piste audio dans l'export final.

**Critères de sortie Phase 3** :
- Un film de lancement complet de 30–60 s enchaînant les 6 générateurs, 5 transitions G-Buffer, 2+ LUTs et synchronisation audio, piloté à 100 % par un fichier `films/launch_01.json`.
- Propriétés de timeline (`ShotWindow`, transitions, `TimeRamp`, audio lookup) couvertes par `pkg/verify`.

---

### Phase 4 — Export film déterministe (studio & DaVinci Resolve)

- [x] Boucle déterministe frame par frame → **PNG 16-bit** + `manifest.json` (BLAKE3 par frame) + `--verify`.
- [x] Aperçu H.264 via FFmpeg externe.
- [x] **Pipeline d'export asynchrone (fin du goulot CPU)** : double-buffering GPU (`render_async` + `readback_rgb48_wait`) → **71,3 fps** en ProRes 4444 1080p60 et **79,8 fps** en HEVC 10-bit.
- [x] **Pipe FFmpeg natif depuis Blood** (`std.sys.spawn_io`, flux `rawvideo rgb48le`) :
  - **ProRes 4444 12-bit** matériel (`prores_videotoolbox`, `-profile:v 4`, `yuv444p12le`) prêt pour DaVinci Resolve.
  - **HEVC 10-bit** matériel (`hevc_videotoolbox`, `Main 10`) et **H.264** (`libx264 -crf 14`).
  - Métadonnées colorimétriques `bt709` intégrées ; muxing audio à venir en Phase 3/4B.
- [ ] **Sorties archival / compositing** :
  - `pkg/ffv1` sans perte RGB48/RGBA64 → `.mkv`.
  - Séquence **OpenEXR 16-bit half-float linéaire** (ou PNG16/TIFF16) + export optionnel des passes AOV (`g0..g3`).
- [~] **Workflow Proxy → Master & reprise sur incident** :
  - [x] `--preset proxy` (720p H.264 `--fast`), `--preset review` (1080p H.264 `--strict`), `--preset master` (4K ProRes 4444 `--strict --verify`).
  - [ ] Reprise sur interruption (`--resume`) sur les exports séquences longues.

**Critères de sortie Phase 4** :
- Export 1080p60 12 s (720 frames) en ProRes 4444 **< 18 s** (vs 60,8 s en PNG16 aujourd'hui) sans fichiers intermédiaires sur disque.
- Export 4K60 12 s en ProRes 4444 **< 60 s**, RAM résidente < 250 Mo.

---

### Phase 5 — Authoring interactif, graphe nodal & CLI/MCP Agent-Native

Découpée en trois incréments pour livrer de la valeur immédiatement sans s'enliser dans un gros éditeur UI trop tôt :

- [x] CLI de base : `pblood view | render | bench | header | lut`.
- [ ] **5A — Studio interactif léger (`pkg/ui` + `pkg/watch`)** :
  - Inspecteur de paramètres en direct (sliders optiques, caméra, générateur) avec export vers `film.json`.
  - Bande de timeline visuelle (blocs de plans, zones de transitions, marqueurs audio, tête de lecture).
  - Vues debug G-Buffer + histogramme / waveform luminance + hot-reload automatique.
- [ ] **5B — Serveur MCP Agent-Native (`pkg/mcp` + `pkg/mcp.stdio`)** :
  - Permet à un agent de diriger, ajuster et valider visuellement un film en boucle fermée :
    - `inspect_film`, `list_generators`, `list_looks`
    - `set_shot`, `add_transition`, `set_look`, `set_keyframes`
    - `render_frame`, `render_contact_sheet` (génère la planche contact + métriques GPU + stats exposition/clipping)
    - `export_film`, `bench`, `verify_determinism`
- [ ] **5C — Graphe nodal sérialisable (`pkg/graph` + `@derive(std.Json)`)** :
  - DAG typé d'opérateurs (`Generator`, `Field`, `Feedback`, `GMerge`, `Optics`, `Overlay`, `Grade`, `Output`) validé statiquement (types de plans, absence de cycles hors nœud `Feedback` explicite).
  - Édition bidirectionnelle : graphe visuel minimaliste dans `pkg/ui` synchronisé sur le même JSON que le serveur MCP.

**Critères de sortie Phase 5** :
- Un agent connecté via `pblood mcp` peut créer ou modifier un film de 3 plans, inspecter la planche contact, ajuster le *rack focus* et l'exposition, vérifier le déterminisme et exporter un MP4/ProRes sans éditer une ligne de code.

---

## 4. Plan d'exécution recommandé (Jalons verticaux M1 → M6)

Plutôt que d'exécuter les phases strictement en cascade (ce qui retarderait le pipe FFmpeg et le hot-reload jusqu'à la fin), voici l'ordre d'exécution optimal par tranches verticales :

| Jalon | Contenu livré | Effet levier |
|---|---|---|
| **M1 (fait)** | Socle déterministe, optique v1, Cellules v1 + Voronoi 2.5D, viewer, PNG16 | Preuve end-to-end sur M4 |
| **M2 (fait)** | 1 CB + `MTLCounterSampleBuffer`, `--strict`/`--fast`, pyramide OPD/halation + DoF near/far + cat-eye + DIC + `g3` motion blur + chrom_ab, tile-culling `gen_cells`, pipe FFmpeg ProRes 4444 / HEVC 10-bit / H.264 double-bufférisé, `film.json` + hot-reload live + vues debug G-Buffer | **113,7 fps** GPU 1080p (`--fast`), **87,0 fps** (`--strict`), ProRes 4444 720 frames en **10,1 s** (6× plus rapide, 0 temp PNG) |
| **M3 (fait)** | Les 6 générateurs organiques complets : Flux laminaires (*curl* RK2 + ping-pong + LRU 8 checkpoints), Voronoi 3D volumétrique GGX, Vogel $O(1)$ Jacobien Fibonacci, Fougère clothoïde + L-system + trichomes, Nervation *Space Colonization* (Murray) + *Physarum* ; vitrine 1 080 frames (`specimen_02_all6.json`) | 6/6 générateurs > 64 fps en 1080p `--strict` (jusqu'à 204 fps sur Vogel), 1 080 f exportées en 12,8 s, `--verify` bit-exact sur Classe A & Classe B |
| **M4 — Langage filmique & Audio** | Transitions G-Buffer A/B (4 types), champs façon Cavalry, flou de mouvement `g3`, audio FFT déterministe, incrustations scientifiques `pkg/svg` + LUT par plan | Permet de monter de vrais films de lancement complets |
| **M5 — Agent-Native (MCP) & Mastering** | Serveur `pblood mcp` (`pkg/mcp.stdio`), export EXR/FFV1/AOV, presets `proxy`/`review`/`master`, film vitrine 4K60 complet (`launch_01`) | Pilotage complet par agent + qualité studio |
| **M6 — Éditeur nodal** | DAG d'opérateurs sérialisable (`pkg/graph`) + éditeur nodal léger dans `pkg/ui` | Extensibilité libre façon TouchDesigner/TiXL |

---

## 5. Budgets de performance & mesures (Mac mini M4, macOS, Metal)

### Mesures réelles — Jalon M3 (6 générateurs organiques, 1080p `--strict` / `MTLMathModeSafe` sur M4)
| Générateur | Classe | `gen` (p50) | GPU total (p50) | Débit 1080p strict | Déterminisme `--verify` |
|---|---|---|---|---|---|
| 0 · `cells` (tuilé 16×16 + mitose) | A | 5,69 ms | **9,01 ms** | **106,3 fps** | bit-exact |
| 1 · `laminar` (*curl* RK2 + ping-pong) | B | 3,82 ms | **9,81 ms** | **98,2 fps** | **bit-exact** (checkpoints 0/30/60) |
| 2 · `voronoi` (3D volumétrique + GGX) | A | 11,85 ms | **15,22 ms** | **64,1 fps** | bit-exact |
| 3 · `vogel` ($O(1)$ Jacobien Fibonacci) | A | 1,20 ms | **4,53 ms** | **204,0 fps** | bit-exact |
| 4 · `fern` (clothoïde + L-system + trichomes) | A | 2,02 ms | **5,40 ms** | **173,1 fps** | bit-exact |
| 5 · `venation` (Space Colonization + Physarum) | B | 4,37 ms | **9,31 ms** | **83,7 fps** | **bit-exact** (checkpoints 0/30/60) |
| **Vitrine 1 080 f (`specimen_02_all6.json`, HEVC 10-bit HW)** | A+B | 4,48 ms | **10,86 ms** | **84,7 fps** (12,75 s total, RSS 69 MiB, GPU 360 MiB) | **100 % bit-exact** |

### Mesures réelles — Jalon M2 (Mac mini M4, macOS, Blood 0.0.26, Metal)
| Mesure | 1080p (`--strict` / `Safe`) | 1080p (`--fast`) | 4K UHD (`--strict`) |
|---|---|---|---|
| Binaire `pblood` (fenêtre + moteur + export) | **2,4 Mo** (frameworks système uniquement) | — | — |
| GPU total film entier (p50 / p95) | **10,19 / 13,72 ms** (gen 6,65 · optics 1,20 · dof/mb 1,55 · hal 0,26 · finish 0,55) | **8,00 / 10,35 ms** (gen 3,70 · optics 1,26 · dof/mb 1,24 · hal 0,26 · finish 0,55) | **44,73 / 50,95 ms** (gen 25,88 · optics 6,21 · dof/mb 7,41 · hal 1,37 · finish 2,72) |
| Débit synchrone (CPU + GPU) | **87,0 fps** | **113,7 fps** | **18,3 fps** (24,6 fps `--fast`) |
| Export 720 frames ProRes 4444 12-bit HW | **10,10 s** (**71,3 fps**), 954 Mo, RSS 68 MiB | — | ~39,5 s (**18,25 fps** mesuré sur 60 f), RSS 199 MiB |
| Export 720 frames HEVC 10-bit HW (`Main 10`) | **9,02 s** (**79,8 fps**), 58 Mo, RSS 69 MiB | — | — |
| Export 720 frames H.264 (`libx264 crf 14`) | **28,37 s** (**25,4 fps**), 168 Mo, RSS 69 MiB | — | — |
| Déterminisme (`--strict --verify`) | **60/60 frames** bit-exact (ordre inverse, `MTLMathModeSafe`) | — | — |

### Mesures réelles — Jalon M1 (baseline historique)
| Mesure | 1080p | 4K UHD |
|---|---|---|
| Binaire `pblood` (fenêtre + moteur + export) | **2,0 Mo** (2 007 827 o), frameworks système uniquement | — |
| Build `blood build` (chaud) | ~7 s | — |
| GPU total film entier (p50 / p95) | **12,9 / 13,5 ms** (gen 9,1 · optics 1,4 · DoF 1,7 · hal 0,2 · finish 0,5) | **52,4 / 54,5 ms** (gen 35,3 · optics 7,5 · DoF 6,6 · hal 0,9 · finish 2,0) |
| Débit synchrone (CPU + GPU) | 79,5 fps | 19,8 fps |
| Fenêtre interactive `pkg/ui` | **60 fps stables**, RSS 99–117 Mo, footprint ~300 Mo | — |
| Export 720 frames PNG16 | 60,8 s (11,8 fps ; encode PNG16 = 45 ms/frame), 7,5 Go | — |
| Mémoire CLI bench | RSS 23 Mo, GPU alloc 187 Mo | RSS 23 Mo, GPU alloc 742 Mo |
| Déterminisme | **60/60 frames** identiques (ordre inverse + cross-process BLAKE3) | — |

### Budgets cibles — Jalon M2+ (sur le même Mac mini M4)
| Métrique | Cible 1080p | Cible 4K UHD |
|---|---|---|
| Générateur (moyenne des 6) | **≤ 4,5 ms** (max 6 ms) | **≤ 18 ms** (max 22 ms) |
| Chaîne optique v2 complète | **≤ 3,5 ms** | **≤ 12 ms** |
| Frame GPU totale (`--strict` / `MTLMathModeSafe`) | **≤ 8,5 ms** (> 115 fps GPU) | **≤ 30 ms** (> 33 fps GPU) |
| Export pipe FFmpeg ProRes 4444 (720 frames) | **< 18 s** (≥ 40 fps), 0 fichier temporaire | **< 60 s** (≥ 12 fps) |
| RAM résidente en export long (3 600 frames) | **< 180 Mo** | **< 250 Mo** |
| Déterminisme (`render --verify`) | **100 % bit-exact** (Classe A & Classe B) | **100 % bit-exact** |

---

## 6. Risques clés & garde-fous

1. **Dérive flottante en mode fast-math** : ne jamais se reposer sur `MTLMathModeFast` pour les exports certifiés. Maintenir `--strict` (`MTLMathModeSafe`) comme mode par défaut de `render` et exiger le respect des budgets GPU dans ce mode.
2. **Explosion mémoire VRAM en 4K lors des transitions A/B + feedback** : 2 G-Buffers complets + pyramide + ping-pong en 4K dépasseraient vite 1,5 Go si alloués en permanence. **Garde-fou** : allocation paresseuse / pooling par alias (`MTLHeap`) et libération des tampons B hors transition.
3. **Lenteur du scrub sur les générateurs itératifs (Classe B)** : rejouer 600 frames depuis `t=0` casserait l'interactivité. **Garde-fou** : checkpoints tous les 30 frames en cache LRU borné (ex. 256 Mo VRAM max) → pire temps de seek ≤ 30 pas de simulation (< 40 ms en 1080p).
4. **Validation locale continue (sans CI cloud)** : chaque jalon doit passer localement `blood check && blood test && blood lint && ./build/pblood render --to 59 --verify` avant commit.

Voir [`README.md`](README.md) pour les commandes et l'architecture du dépôt.
