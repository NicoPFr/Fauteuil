# Objectif de Fauteuil

Atteindre le niveau de confort, de fluidité et de cohérence que l’on attend de Netflix, Disney+, Prime Video et Max. Fauteuil doit permettre de choisir, lancer, reprendre et enchaîner ses vidéos dans une application macOS native, avec la même facilité pour les fichiers locaux et le catalogue YouTube.

## Priorités

1. **Lire et reprendre.** Dès le clic sur **Lire**, le lecteur prend le relais. L’image, le son et la position de reprise sont corrects. Les passages entre la fenêtre et le plein écran préservent la lecture. Une commande visible par action, des raccourcis fiables et un indicateur discret suffisent pendant l’attente. Un échec indique clairement comment réessayer ou revenir à la fiche.
2. **Trouver ses vidéos.** L’accueil donne un accès direct à la reprise, aux abonnements et aux séries. La recherche accepte titres et liens YouTube. Une fiche présente le résumé et les actions avant de lancer la lecture. Les séries réunissent leurs copies locales et en ligne, identifient les saisons et retrouvent les épisodes manquants. Les éditions distinctes restent séparées, avec des rapprochements fondés sur les métadonnées plutôt que sur des titres codés en dur.
3. **Bien finir une vidéo.** Si la lecture automatique est activée et qu’un épisode suivant est identifié, il se lance après cinq secondes, avec la possibilité d’annuler. En fin de série ou de vidéo indépendante, le lecteur reste ouvert et propose des titres à choisir. Le hors-ligne passe en premier quand on regarde une copie locale.
4. **Rendre le hors-ligne prévisible.** Une copie disponible peut être lue sans connexion, à la bonne position, depuis sa fiche ou sa série. À la fin ou s’il reste moins de trente secondes, Fauteuil nettoie ses copies temporaires. Les fichiers personnels et les vidéos gardées explicitement restent disponibles. Les téléchargements explicites affichent une barre et un pourcentage.
5. **Soigner l’interface.** Contrôler la lisibilité et la hiérarchie de l’accueil, des fiches et du lecteur, depuis la taille minimale jusqu’au plein écran. Vérifier la navigation au clavier, VoiceOver, le contraste et le réglage macOS **Réduire les animations**. Les thèmes donnent du caractère à l’application et laissent les jaquettes, les textes et les commandes lisibles.

## Critères de validation

| Parcours | Cible |
| --- | --- |
| Clic sur **Lire** | Le lecteur s’affiche en 100 ms ou moins au 95ᵉ percentile. Mesurer séparément le délai jusqu’aux premières images. |
| Premières images | Au 95ᵉ percentile, viser 1 seconde en local et 5 secondes à froid sur YouTube avec une connexion stable. Mesurer séparément les vidéos déjà préparées et les reprises à distance. |
| Lecteur natif | Dix allers-retours fenêtre et plein écran pendant une lecture locale puis progressive, avec image, son et position conservés. |
| Catalogue et fin de lecture | Tester plusieurs chaînes et séries avec des titres variables, des éditions distinctes, des trous dans la numérotation et des copies renommées. Vérifier l’enchaînement à cinq secondes, son annulation et les suggestions après le dernier épisode. |
| Installation et stockage | Tester une installation neuve et une mise à jour sur Apple Silicon et Intel. Mesurer la taille de l’application et du cache, puis contrôler la conservation des vidéos hors ligne et la suppression des copies temporaires. |

## Méthode

Mesurer d’abord les parcours sur une version de référence. Comparer les versions avec les mêmes médias et conditions de test, en associant les mesures aux résultats de `make test` et `make test-native`. Prioriser les régressions qui empêchent de trouver, lire ou reprendre une vidéo, puis les frictions visuelles et les lenteurs. L’objectif se valide sur les parcours complets dans l’application installée, avec les résultats et les limites consignés.

## Migration vers une application intégralement compilée

Retirer les interpréteurs, scripts embarqués et dépendances Python de l’application, du code source, du build et des tests. La migration garde les fichiers, profils, positions, playlists et réglages existants. La version installée et les publications GitHub partagent la même version après validation sur Apple Silicon et Intel.

Un agent indépendant relit chaque lot pendant la migration. Sa revue couvre notamment les régressions, la sécurité, la consommation de ressources et les tests. Les constats et les validations reproductibles figurent dans [le suivi de migration](docs/MIGRATION-COMPILEE.md).
