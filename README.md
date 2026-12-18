<p align="center"><img src="docs/assets/icon.png" width="112" alt="Icône de Fauteuil, un fauteuil rouge de cinéma"></p>

# Fauteuil — Médiathèque et lecteur vidéo pour macOS

Fauteuil rassemble **tes vidéos locales, tes playlists YouTube et tes replays Twitch** dans une médiathèque personnelle sur Mac. Regarde tes vidéos dans l’application, reprends au dernier arrêt et garde une sélection pour le hors ligne.

[**Télécharger · Apple Silicon**](https://github.com/NicoPFr/Fauteuil/releases/latest/download/Fauteuil-macOS-Apple-Silicon.zip) · [**Télécharger · Intel**](https://github.com/NicoPFr/Fauteuil/releases/latest/download/Fauteuil-macOS-Intel.zip)

macOS 13 ou ultérieur. Dans ** → À propos de ce Mac**, choisis Apple Silicon si ton Mac affiche **Puce Apple**, ou Intel s’il affiche **Processeur Intel**. Tu peux lire tes fichiers locaux sans compte Google.

[Site de Fauteuil](https://nicopfr.github.io/Fauteuil/) · [Dernière version](https://github.com/NicoPFr/Fauteuil/releases/latest) · [English](docs/README.en.md)

![Accueil de la médiathèque vidéo Fauteuil sur macOS, avec des séries et des films fictifs](docs/assets/home.jpg)

## Tes vidéos, de la bibliothèque à la lecture

| Tu veux… | Dans Fauteuil |
| --- | --- |
| **Organiser ta médiathèque** | Ajoute tes films et épisodes depuis leur emplacement. Fauteuil regroupe les séries par saison et ordonne les épisodes. |
| **Suivre une playlist YouTube** | Colle le lien d’une playlist publique. Connecte ton compte Google pour retrouver tes abonnements et tes playlists personnelles. Les Shorts et les vidéos de trois minutes ou moins sont écartés des résultats. |
| **Regarder un replay Twitch** | Colle un lien `twitch.tv/videos/…` dans la recherche. La fiche du replay public s’ouvre avec les boutons **Lire** et **Garder hors ligne**. |
| **Regarder tout de suite** | Quand le format le permet, la lecture commence pendant le téléchargement. En cas d’échec, Fauteuil prépare une copie temporaire. |
| **Reprendre ou enchaîner** | Reprends à la dernière position. Le lecteur propose l’épisode suivant après cinq secondes, ou d’autres titres à la fin de la série. |
| **Préparer une sélection hors ligne** | Conserve des titres ou une sélection. Fauteuil nettoie les copies temporaires après visionnage et laisse les fichiers personnels à leur emplacement. |

![Playlist dans Fauteuil avec épisodes ordonnés et état des copies hors ligne](docs/assets/playlists.jpg)

Dans le lecteur, **Espace** met en pause ou reprend, **← / →** sautent dix secondes, **F** bascule le plein écran et **Échap** revient à la fiche ou quitte le plein écran.

*Les deux captures utilisent une bibliothèque de démonstration.*

[Organiser ses films et séries sur Mac](https://nicopfr.github.io/Fauteuil/guides/organiser-videos-locales-sur-mac/) · [Regarder des playlists YouTube hors ligne sur Mac](https://nicopfr.github.io/Fauteuil/guides/playlists-youtube-hors-ligne-sur-mac/) · [Revoir un replay Twitch sur Mac](https://nicopfr.github.io/Fauteuil/guides/replays-twitch-hors-ligne-sur-mac/)

## Installation sur Mac

Le guide détaille le choix de la version macOS, la mise à jour et le premier test de lecture. [Installer et mettre à jour Fauteuil](https://nicopfr.github.io/Fauteuil/guides/installer-sur-mac/)

1. Télécharge l’archive [Apple Silicon](https://github.com/NicoPFr/Fauteuil/releases/latest/download/Fauteuil-macOS-Apple-Silicon.zip) ou [Intel](https://github.com/NicoPFr/Fauteuil/releases/latest/download/Fauteuil-macOS-Intel.zip) selon ton Mac.
2. Décompresse l’archive, quitte l’ancienne application et déplace **Fauteuil.app** dans Applications. Choisis **Remplacer** si macOS te le propose. Tes vidéos et réglages sont conservés.
3. Ouvre Fauteuil. Les [outils de lecture et de téléchargement](docs/RUNTIME.md) sont inclus dans l’application. Utilise **Bibliothèque → Ajouter des vidéos** pour tes fichiers personnels.

À partir de la version 1.5.29, ouvre simplement l’application décompressée et
accepte l’installation dans **Applications**. Fauteuil vérifie ensuite les
nouvelles versions à l’ouverture. Le menu **Fauteuil → Rechercher des mises à
jour…** permet aussi de vérifier à tout moment. Une fois la mise à jour
téléchargée et vérifiée, tu choisis quand remplacer la copie installée et
redémarrer.


Apple n’a pas notarié la release. macOS peut demander une confirmation dans **Réglages Système → Confidentialité et sécurité** au premier lancement. [Documentation Apple](https://support.apple.com/fr-fr/102445)

## Questions fréquentes

**Faut-il un compte Google ?** Seulement pour synchroniser les abonnements et les playlists personnelles. La médiathèque locale et les playlists publiques ajoutées par lien sont utilisables sans compte Google. [Configuration Google](docs/CONFIGURER_GOOGLE.md)

**Où restent mes vidéos et mes réglages ?** Les fichiers ajoutés restent à leur emplacement. Fauteuil conserve les copies préparées, les métadonnées et les préférences sur le Mac. Les jetons durables sont stockés dans le Trousseau. [Architecture et stockage](docs/ARCHITECTURE.md)

**Comment enregistrer la TV d’Orange ?** Sur macOS 15 ou ultérieur, lance le programme dans l’onglet **TV d’Orange**, puis ouvre **Enregistrer**. Avec **Enregistrer en arrière-plan, son du Mac coupé**, Fauteuil passe derrière les autres fenêtres et coupe la sortie audio active du Mac pendant la capture. La piste audio reste demandée pour le fichier. Laisse la fenêtre ouverte sur l’onglet Orange. Cliquer sur **Arrêter** enregistre le MP4 dans `~/Movies/Fauteuil/TV d’Orange`. Les programmes dont macOS protège l’image peuvent apparaître noirs dans la capture.

**Tous les titres YouTube sont-ils disponibles ?** La disponibilité dépend des restrictions de la vidéo et des formats proposés par YouTube. Enregistre uniquement les contenus que tu es autorisé à télécharger.

[Configurer le compte YouTube et Google](https://nicopfr.github.io/Fauteuil/guides/connecter-youtube-a-fauteuil/) · [Retrouver les fichiers de Fauteuil sur Mac](https://nicopfr.github.io/Fauteuil/guides/stockage-et-confidentialite/) · [Comparer les versions macOS](https://nicopfr.github.io/Fauteuil/versions/)

## Code et contribution

L’interface utilise SwiftUI, AppKit et AVKit. Les services locaux utilisent Python et SQLite. Avec les outils en ligne de commande Xcode et Python 3.11 ou ultérieur, `make build` produit `build/Fauteuil.app`. `make universal` produit le bundle pour les deux architectures, et `make test` utilise Node.js pour les tests Web. La commande `python3 scripts/demo.py` présente une bibliothèque fictive sur le port 8767.

[Architecture](docs/ARCHITECTURE.md) · [Objectif produit](objectif.md) · [Contribuer](CONTRIBUTING.md) · [Kit de présentation](docs/press/README.md) · [Licence MIT](LICENSE)

*Fauteuil est un projet indépendant.*
