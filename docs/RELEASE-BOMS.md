# Synchroniser les SBOM de Fauteuil

L’outil compilé `fauteuil-dist` vérifie les empreintes des archives et les SBOM,
puis synchronise les inventaires avec Dependency-Track et GLPI. Le workflow le
construit avec la version de Go définie dans `go.mod`.

Le workflow [Synchronize release BOMs](../.github/workflows/release-boms.yml)
s’exécute après publication d’une release. La release doit contenir les deux
archives de distribution `Fauteuil-macOS-Apple-Silicon.zip` et
`Fauteuil-macOS-Intel.zip`, avec leurs empreintes dans `SHA256SUMS.txt`.

GitHub Actions vérifie les empreintes, examine le contenu de chaque ZIP sur
l’architecture correspondante et ajoute les deux fichiers CycloneDX
`*.cdx.json` à la release. Une relance réutilise un SBOM joint si son empreinte
d’archive concorde. Le fichier et son identifiant CycloneDX sont ainsi conservés.

Pour reprendre une release existante, déclencher le workflow depuis l’onglet
**Actions** avec son tag. Pour une release immuable, lancer le workflow sur le
brouillon, vérifier les pièces jointes, puis publier. Si un autre workflow
publie la release avec `GITHUB_TOKEN`, l’événement ne déclenche pas de second
workflow. Le workflow de publication peut appeler `release-boms.yml` via
`workflow_call` avec le tag et `permissions.contents: write`.

## Connecter les services

La publication sur GitHub fonctionne avec le jeton du workflow. Pour connecter
un service externe, configurer ses paramètres dans **Settings → Secrets and
variables → Actions**. Chaque destination est activée par sa propre URL HTTPS
et les deux syncs externes démarrent après la publication de la release.

| Destination | Variables GitHub Actions | Secrets GitHub Actions |
| --- | --- | --- |
| Dependency-Track | `DTRACK_URL`, URL de base du **serveur API** | `DTRACK_API_KEY` |
| GLPI | `GLPI_API_URL`, URL de l’API V1 se terminant par `/apirest.php`, `GLPI_SOFTWARE_ID` et `GLPI_PROJECT_ID` | `GLPI_USER_TOKEN` et `GLPI_APP_TOKEN` si l’instance exige un jeton applicatif |

Dans Dependency-Track, donner au compte d’intégration les droits `BOM_UPLOAD`
et `PROJECT_CREATION_UPLOAD`. L’API accepte le SBOM pour traitement asynchrone.
Chaque paquet est identifié par le tag, l’architecture et le SHA-256 du ZIP.

Dans GLPI, utiliser les identifiants du logiciel et du projet existants. Le
compte doit pouvoir lire le projet et le logiciel, créer des versions du
logiciel et lier ce dernier au projet. La version GLPI conserve le lien de la
release, celui du SBOM et les empreintes du ZIP et du binaire installé. Les
relevés OBOM des postes peuvent être rapprochés dans l’inventaire privé au
moyen de ces empreintes. Le workflow traite exclusivement les SBOM des paquets
distribués.

Les deux API doivent être joignables depuis le runner GitHub. Si elles sont
réservées au réseau interne, exécuter le job `synchronize` sur un runner de
confiance qui a accès à ce réseau.
