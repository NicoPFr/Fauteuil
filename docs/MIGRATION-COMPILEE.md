# Migration compilée de Fauteuil

Fauteuil 1.5.33 sert de référence pour la lecture, les données et le parcours de mise à jour. Son interface Swift repose sur une passerelle et un service de téléchargement Python. Les archives publiées embarquent CPython, Deno, yt-dlp, FFmpeg et FFprobe.

## Travail en parallèle

| Périmètre | Contrôles de compatibilité |
| --- | --- |
| Passerelle et stockage | Chargement d’une copie du catalogue SQLite, profils, positions, chemins et lectures AVKit, permissions et callbacks |
| Sources et téléchargements | YouTube et Twitch publics, téléchargement progressif, reprises, pistes audio, contrôle de l’espace, nettoyage et hors-ligne |
| Build et distribution | Apple Silicon et Intel, inventaires CycloneDX, sommes de contrôle, signature, installation et mise à jour |
| Revue indépendante | Diff, lint, analyse des dépendances, tests de régression et vérification des bundles |

## Constats de l’audit

- L’ancienne interface web de développement dupliquait des parcours désormais natifs. Son retrait réduit le périmètre à migrer et supprime les tests Node associés.
- Certaines routes JSON de la passerelle actuelle valident le jeton de session. Le portage applique la validation aux opérations de l’application et réserve des liens signés aux requêtes AVKit.
- Le prototype YouTube compilé a obtenu les métadonnées de deux vidéos de référence. La lecture a échoué sur les deux avec les formats testés. La validation YouTube exige une lecture réelle et un fichier hors ligne lisible avant le basculement.
- Le champ `fileDetails` décrit le fichier d’origine et reste réservé à son propriétaire. Il ne fournit pas d’URL de lecture ou de téléchargement. Les règles de l’API prévoient une autorisation écrite de YouTube pour stocker des copies. [Ressource vidéo](https://developers.google.com/youtube/data/reference/rest/v3/videos#fileDetails) · [Conditions de l’API YouTube](https://developers.google.com/youtube/terms/developer-policies#e.-handling-youtube-data-and-content)
- Le contrôle de distribution inspecte les fichiers et métadonnées d’archives sans lancer le contenu. Il détecte notamment les scripts, interpréteurs, exécutables hors format et liens sortants. Il complète la vérification des dépendances et la signature du bundle.
- OSV signale des avis sur la copie vendue de `setuptools 70.3.0` référencée dans le SBOM Intel 1.5.33. Le relevé par paquet ne mesure pas si ce composant est utilisé par Fauteuil. Certains composants de l’ancien SBOM sont dépourvus de PURL ou de CPE et échappent à ce relevé.
- Le premier audit Go avec 1.26.4 signalait des avis dans la bibliothèque standard. Go 1.26.12 est la version minimale retenue. L’analyse de l’outil de distribution avec cette version ne signale aucune vulnérabilité connue.
- La recette FFmpeg cible le correctif 8.1.4. Le SHA-256 est établi à partir de l’archive source vérifiée avec la [clé de publication FFmpeg](https://ffmpeg.org/download.html#releases).

## Contrôles reproductibles

```sh
go vet ./...
go test -race ./...
go run golang.org/x/vuln/cmd/govulncheck@v1.11.0 ./...
go build -trimpath -o build/fauteuil-dist ./cmd/fauteuil-dist
build/fauteuil-dist audit-bundle ~/Applications/Fauteuil.app
```

Le dernier contrôle rejette la version de référence 1.5.33, qui contient encore les runtimes à retirer. La vérification de l’archive Intel publique et de son SBOM passe avec l’outil compilé sur Apple Silicon et sous Rosetta.

## Candidate compilée

`fauteuil-build` assemble dans un dossier de test le lecteur Swift, le service
Go et les deux exécutables FFmpeg. Il signe le bundle et contrôle son contenu
avant de déplacer le résultat. Cette candidate a son propre profil de build
pendant la validation des parcours encore en portage.

```sh
go build -trimpath -o build/fauteuil-build ./cmd/fauteuil-build
build/fauteuil-build -ffmpeg-runtime /chemin/vers/les/outils -output build/candidate/Fauteuil.app
```

Le dossier d’outils contient les répertoires d’architecture `arm64` et
`x86_64`, avec `bin/ffmpeg`, `bin/ffprobe`, leurs licences et
`FFmpeg-SOURCES.txt`. La recette FFmpeg prépare ces fichiers. Pour une
architecture unique, seul son dossier est nécessaire.

Le 14 décembre 2026, la candidate Apple Silicon a passé la vérification de
signature, le contrôle du bundle et la génération du SBOM. Elle occupe
65 Mio sur le disque, contre 204 Mio pour la 1.5.33 installée sur ce Mac.
Le service de la candidate a indexé une vidéo de test H.264/AAC et l’a
servie en HTTP 206 par une URL signée. `go test -race ./...` et
`go vet ./...` passent sur ce premier palier. Les tests de parité du
catalogue en ligne et du parcours de mise à jour restent à réaliser.

La candidate universelle (127 Mio) a également passé le test
`TestPackagedPlayback` sur Apple Silicon et sous Rosetta pour Intel.
Le test ouvre une base de reprise héritée, décode la vidéo et l’audio
depuis une URL locale signée et vérifie que la position est conservée
après redémarrage du service. Il vérifie aussi que l’ancienne URL est
refusée après ce redémarrage.

Le mécanisme de mise à jour de la 1.5.33 vérifie l’ancien agencement du runtime
avant remplacement. Le parcours du premier passage consiste à ouvrir la
candidate, dont l’installateur accepte le nouveau runtime. Le test natif
exerce le remplacement dans un dossier Applications temporaire, avec des
bundles signés de test. Il vérifie qu’un outil manquant laisse l’ancienne copie
en place et que la validation relit les métadonnées après le remplacement.
Le parcours de téléchargement depuis la release publique reste à vérifier.

Le service Go interroge le catalogue YouTube avec le compte Google
connecté et conserve l’historique des recherches par profil dans la base
existante. Les résultats privilégient les copies hors ligne et restent
consultables dans le catalogue local lorsque YouTube est indisponible.
Les tests couvrent les doublons, les Shorts, le synopsis et la recherche
par lien d’une copie locale. Le parcours connecté reste à valider avec un
compte réel.

Les abonnements et les tendances françaises passent aussi par le service
Go. Le flux réutilise le cache des versions précédentes. Les publications
récentes sont chargées via les playlists de chaînes, puis enrichies par
lots avec leurs durées et leurs compteurs de vues. En cas d’échec partiel,
les vidéos déjà chargées des chaînes toujours suivies restent visibles.
Les tests utilisent des réponses YouTube simulées.

Le regroupement des séries est calculé dans le service Go à partir du
catalogue existant. Il utilise le titre, la chaîne, les épisodes numérotés
et les playlists de saison. Il distingue les éditions séparées dans le
temps et applique les associations aux copies hors ligne. Les tests
vérifient aussi que la lecture suivante privilégie la copie locale.
Le service Go actualise les séries suivies et les séries détectées dans le
catalogue. Il consulte les publications de la chaîne et cherche dans ses
archives lorsqu’une numérotation présente un trou. Les notifications
distinguent les nouvelles sorties des anciens épisodes retrouvés.
Le parcours complet avec un compte Google réel reste à vérifier.

Le service Go lit les instantanés YouTube chiffrés déjà enregistrés dans
le format FH1. Les fiches et l’historique fusionnent ces données avec les
visionnages importés du même profil. La déconnexion retire l’instantané
synchronisé et ses secrets du Trousseau. Les tests vérifient la reprise
d’un instantané compatible avec l’ancien format, son intégrité et la
séparation entre profils. Le service Go demande aussi les nouvelles archives Google en arrière-plan.
Les tests simulent la reprise après redémarrage, la fusion des exports et les
erreurs temporaires. Le parcours connecté reste à vérifier avec un compte réel.

La CI prévoit un job dédié à la candidate compilée sur Apple Silicon et Intel.
Chaque runner exécute la suite native avec une passerelle de test compilée en
Go. Elle couvre notamment la continuité du lecteur AVKit, Twitch et la lecture
hors ligne pendant un téléchargement. Les deux vidéos de test synthétiques
sont remuxées par le FFmpeg épinglé, y compris sur Intel. Le runner vérifie
ensuite le bundle signé, teste la lecture et la reprise sur une base SQLite
héritée, et dépose une archive auditée avec son SBOM et son empreinte SHA-256.

La validation locale du job a exercé son assemblage, son test de lecture
et son inventaire sur Apple Silicon. Elle a réutilisé les binaires FFmpeg
de la version installée. Les runners GitHub construiront FFmpeg depuis les
sources épinglées avant le test.

La recette épinglée de FFmpeg 8.1.4 a également produit les outils x86_64
utilisés pour assembler l’archive Intel. La lecture et la reprise ont passé
`TestPackagedPlayback` sous Rosetta. L’audit du ZIP, son SBOM et son
empreinte SHA-256 ont été vérifiés. La suite intégrale sous macOS Intel reste
à valider.

Le runner Apple Silicon a validé le ZIP compilé et les tests natifs. Sur
`macos-15-intel`, le test de l’interface s’est arrêté sur une assertion Metal
signalée pour les fenêtres SwiftUI de cette image. Les prochaines exécutions
utilisent `macos-26-intel` et gardent les mêmes assertions.
[Incident de l’image Intel](https://github.com/actions/runner-images/issues/15251)

Le job d’assemblage attend les deux suites natives. Il vérifie que les SBOM
décrivent la même version et le même build, que la source de FFmpeg correspond
aux deux bundles et que chaque archive valide son empreinte dans le manifeste
commun. L’artefact d’assemblage est réservé aux essais de distribution.
Le bloc d’assemblage a été exécuté localement sur les deux archives
produites par GitHub et a validé leurs empreintes avec la source FFmpeg.
Le test natif Intel sur le runner macOS 26 a échoué et le job d’assemblage
hébergé attend sa réussite.

L’audit Go détectait deux avis dans le module réseau à la version 0.63.0.
La mise à jour vers 0.64.0 résout ces avis. Les tests Go et le nouvel audit
passent avec cette dépendance.

Le générateur `go run ./cmd/fauteuil-season-sounds -output <dossier>` recrée
les neuf ambiances sonores de saison. Les AAC du portage sont identiques
octet pour octet à ceux du générateur d’origine avec le même FFmpeg.

Le téléchargement historique utilise une commande Go pour estimer l’espace
nécessaire, produire le plan des pistes et générer la page locale près de la
vidéo quand une couverture existe. La vérification du bundle inventorie cette
commande et sa bibliothèque standard. Le lanceur progressif historique reste
à remplacer.

Le service récupère au démarrage les demandes de suppression inachevées et
libère le tampon HLS des copies finalisées. Il utilise aussi l’historique
pour retrouver les copies temporaires déjà visionnées. Le nettoyage
préserve les fichiers personnels, les copies gardées hors ligne et les
reprises récentes. Un transfert interrompu non enregistré peut être nettoyé
après 24 h si le marqueur de Fauteuil identifie un processus arrêté.

Un test maintient un transfert Twitch ouvert dans le service Go et vérifie
qu’une autre vidéo hors ligne reste lisible par requête HTTP Range et que sa
position s’enregistre. Un test de distribution vérifie aussi le remplacement
atomique d’un bundle existant dans un dossier temporaire.

L’essai réseau Twitch a vérifié 20 secondes d’audio et de vidéo d’un replay
public avec les outils FFmpeg embarqués. Le test du bundle ferme le canal
ouvert par le lanceur et confirme que le service s’arrête proprement. La CI
vérifie aussi le démarrage du service depuis l’application signée dans une
médiathèque temporaire.
