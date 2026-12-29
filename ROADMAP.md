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
| **M4** | **Transitions G-buffer, champs, pistes, audio, titres, film `launch_01`** | **fait** |
| M5 | Tenir les budgets GPU, serveur MCP, sorties d'archivage | **prochain** |
| M6 | Studio interactif puis graphe nodal | ensuite |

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

### M3 et M4 à charge égale (1080p, `--strict`)

Mesures prises en alternance sur les deux versions, médiane de trois passes de 90 images (une image sur deux).
**La machine était occupée par d'autres travaux** (charge moyenne de 12 à 18) : ces chiffres comparent les versions, ils
ne donnent pas la vitesse d'une machine au repos.

| Générateur | GPU total M3 | GPU total M4 | `gen` M3 | `gen` M4 | `sim` M4 |
|---|---|---|---|---|---|
| `cells` | 20,9 ms | 21,1 ms | 12,9 ms | 10,5 ms | |
| `laminar` | 21,6 ms | 23,6 ms | non comparable | 2,8 ms | 12,6 ms |
| `voronoi` | 21,2 ms | 22,0 ms | 14,5 ms | 14,1 ms | |
| `vogel` | 5,3 ms | 6,5 ms | 1,2 ms | 1,9 ms | |
| `fern` | 5,9 ms | 6,7 ms | 2,0 ms | 2,8 ms | |
| `venation` | 24,2 ms | 24,8 ms | non comparable | 4,2 ms | 10,7 ms |

`sim` compte ici deux pas de simulation par image mesurée ; en lecture normale, il n'y en a qu'un.

Pour mémoire, M3 avait mesuré 4,5 à 15,2 ms au total par générateur sur une machine apparemment au repos.

### `launch_01` (même machine chargée)

| Mesure | 1080p | 4K |
|---|---|---|
| Image GPU médiane, sur tout le film | 20,5 ms | 73,2 ms |
| Transition `transfer` | 17,2 ms | 83,4 ms |
| Transition `depth` | 20,4 ms | 67,8 ms |
| Mémoire GPU allouée au plus haut | 462 Mio | **1 263 Mio** |
| Mémoire résidente en bench | 91 Mio | 94 Mio |

### Cibles, à valider sur une machine au repos

| Mesure | 1080p | 4K | Aujourd'hui |
|---|---|---|---|
| Image simple | ≤ 8,5 ms | ≤ 30 ms | non tenu pour `voronoi`, `cells` et les simulations |
| Image de transition | ≤ 16 ms | ≤ 50 ms | non tenu en 4K |
| Mémoire GPU | ≤ 500 Mio | ≤ 1 000 Mio | non tenu en 4K |

---

## 4. M5 : tenir les budgets, puis ouvrir aux agents

Dans cet ordre. La performance passe d'abord, parce que le MCP et le studio en dépendent.

1. [ ] **Banc fiable.** `pblood bench --json`, refus ou avertissement quand la machine est chargée, référence
   enregistrée par générateur et par transition. *Sortie : deux passes au repos à moins de 5 % d'écart.*
2. [ ] **Voronoi 3D** (le plus lourd) : tri des cellules par tuile, tranches cachées ignorées. *Sortie : `gen` ≤ 6 ms.*
3. [ ] **Simulations** : grille fixe indépendante de la résolution de sortie. Elle corrige aussi un défaut : la forme du
   flux peut différer entre un brouillon 720p et un master 4K. *Sortie : même forme en 720p, 1080p et 4K, pas ≤ 2 ms.*
4. [ ] **Mémoire 4K** : `MTLHeap` avec alias entre le G-buffer B et les cibles de l'optique. *Sortie : ≤ 1 000 Mio.*
5. [ ] **Physarum à agents** : 10⁵ à 10⁶ agents, dépôt en virgule fixe atomique pour rester déterministe.
   *Sortie : `--verify` complet.*
6. [ ] **Serveur `pblood mcp`** (`pkg/mcp.stdio`) : `inspect_film`, `set_shot`, `add_transition`, `set_keyframes`,
   `render_frame`, `contact_sheet`, `verify`, `export_film`. *Sortie : un agent crée, corrige et exporte un film de
   trois plans sans toucher au code.*
7. [ ] **Archivage** : FFV1 RGB48, EXR demi-flottant linéaire, passes G-buffer séparées, `--resume`.
8. [ ] **Master 4K60 de `launch_01`** en ProRes 4444, vérifié bit à bit et relu dans DaVinci Resolve.

## 5. M6 : studio, puis graphe nodal

- [ ] **Studio léger** (`pkg/ui`) : curseurs en direct réécrits dans `film.json`, bande de timeline (plans, transitions,
  forme d'onde), histogramme.
- [ ] **Graphe typé** (`pkg/graph`) : `Generator`, `Field`, `Feedback`, `Merge`, `Optics`, `Overlay`, `Output`. Types
  vérifiés, cycles interdits hors `Feedback`, même JSON que le MCP.
- [ ] **Éditeur visuel** du graphe, seulement une fois le format éprouvé par le MCP.

---

## 6. Principes qui ne changent pas

1. **Blood décide, Metal exécute.** Les structures GPU sont générées depuis Blood pour le shader *et* pour le moteur ; un
   en-tête périmé est refusé au démarrage.
2. **`t = frame / fps`.** `compose` est pure. Les simulations se rejouent depuis un checkpoint, tous les 30 pas.
3. **On n'anime pas ce qui définit une simulation.** `density`, `scale` et `wobble` sont refusés sur `laminar` et
   `venation`, car chaque image rejouerait tout depuis zéro.
4. **`--strict` par défaut** pour tout export.
5. **Validation locale**, sans CI distante : `blood check`, `blood test`, `blood lint`, puis `render --verify`.

## 7. Historique des mesures publiées

| Jalon | 1080p `--strict` | 4K | Export de 720 images 1080p |
|---|---|---|---|
| M1 | 12,9 ms GPU | 52,4 ms | 60,8 s (PNG16) |
| M2 | 10,2 ms GPU | 44,7 ms | 10,1 s (ProRes 4444), 9,0 s (HEVC) |
| M3 | 10,9 ms GPU (`specimen_02_all6`) | non mesuré | non mesuré |

Les films diffèrent d'un jalon à l'autre : ces lignes ne se comparent pas directement.
