# Outils inclus dans Fauteuil

Les archives de Fauteuil contiennent les outils pour l’architecture indiquée dans leur nom. Le premier lancement utilise ces fichiers dans le bundle. Les téléchargements restent dans le dossier de médias de Fauteuil et survivent au remplacement de l’application.

| Outil | Version et provenance |
| --- | --- |
| Python 3.13.18 | [Astral python-build-standalone, 20261110](https://github.com/astral-sh/python-build-standalone/releases/tag/20261110) · [Licence Python](https://docs.python.org/3.13/license.html) |
| Deno 2.9.8 | [Code source et licence MIT](https://github.com/denoland/deno/tree/v2.9.8) |
| yt-dlp 2026.11.23 | [Code source, licence et archives upstream](https://github.com/yt-dlp/yt-dlp/releases/tag/2026.11.23) |
| FFmpeg et FFprobe 8.1.3 | [Archive des sources](https://ffmpeg.org/releases/ffmpeg-8.1.3.tar.xz) · [Recette de compilation](../scripts/build-bundled-ffmpeg.sh) |

FFmpeg et FFprobe sont exécutés comme des outils séparés. Ils sont compilés en LGPL avec la prise en charge de HTTPS via Secure Transport. Le bundle inclut les licences et l’empreinte des sources. Les empreintes des autres téléchargements sont enregistrées dans [bundle-runtime.sh](../scripts/bundle-runtime.sh).

## Construire une archive

Avec les outils de compilation Xcode et un Python de développement, lance
`FAUTEUIL_BUNDLE_RUNTIME=1 bash scripts/build-app.sh arm64 build/Fauteuil.app`
sur Apple Silicon, ou remplace `arm64` par `x86_64` sur un Mac Intel.
`bash scripts/test-bundled-runtime.sh build/Fauteuil.app` teste la lecture
progressive et la conservation hors ligne à partir de fichiers de test locaux.
Un FFmpeg avec libx264 est utilisé uniquement pour fabriquer les vidéos de test.

## Nomenclature logicielle (SBOM)

Le fichier CycloneDX 1.6 décrit le contenu de l’archive construite, avec les
architectures, les versions observées et les empreintes SHA-256 de l’archive et
des exécutables identifiés. Le workflow CI joint ce fichier à l’archive macOS.

```sh
python3 scripts/generate-sbom.py build/Fauteuil-macOS-universal.zip \
  build/Fauteuil-macOS-universal.cdx.json
```

Le script accepte aussi une application `.app`. Utilise Python 3.11 ou
ultérieur sur macOS. Le script interroge les versions des outils embarqués
dans les paquets Fauteuil de confiance. Lire un runtime Intel sur Apple Silicon
nécessite Rosetta.

Le champ `compositions` signale un inventaire transitif partiel. Les composants
internes de Python et de Deno y figurent lorsque leur identité et leur version
sont observables. Les dépendances fournies par macOS sont signalées comme externes.
