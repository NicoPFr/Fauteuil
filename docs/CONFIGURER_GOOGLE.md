# Connecter ton compte Google à Fauteuil

La connexion sert à lire tes abonnements YouTube et à proposer leurs dernières vidéos. Le flux de recommandations personnalisé de YouTube n’est pas exposé à l’API publique.

## Première connexion

Dans **Abonnements**, clique sur **Continuer avec Google**. Choisis ton compte dans la fenêtre système et confirme l’accès en lecture seule à YouTube. Fauteuil revient au premier plan et actualise tes abonnements dès que Google confirme la connexion. Si la fenêtre système est indisponible, le navigateur par défaut prend le relais.

### Configurer une édition de développement

L’import d’un fichier JSON dans **Options de connexion…** est prévu pour les éditions compilées sans client OAuth embarqué. Dans une édition de distribution configurée, le client est déjà inclus.

1. Crée ou sélectionne un projet dans Google Cloud et [active YouTube Data API](https://console.cloud.google.com/apis/library/youtube.googleapis.com).
2. Dans [Google Auth Platform](https://console.cloud.google.com/auth/branding), renseigne la présentation de l’application et l’audience. En mode Test, ajoute l’adresse du compte Google aux utilisateurs test.
3. Dans [Clients](https://console.cloud.google.com/auth/clients), crée un client de type **Application de bureau** et télécharge le fichier JSON. Dans Fauteuil, ouvre **Abonnements → Options de connexion…** pour choisir ce fichier.

## Reconnexion

Clique sur **Reconnecter Google** depuis **Abonnements** lorsque Fauteuil indique que l’autorisation a expiré. Si Fauteuil affiche **Réparer la connexion…**, sélectionne le même fichier JSON.

Pour un projet de type Externe en mode Test, Google limite à sept jours le jeton de renouvellement utilisé pour les abonnements YouTube. [Expiration des jetons OAuth chez Google](https://developers.google.com/identity/protocols/oauth2#expiration)

Le secret d’un client importé et le jeton de renouvellement sont conservés dans le trousseau macOS. Le flux d’autorisation utilise PKCE et redirige vers `127.0.0.1` sur le Mac.

## Historique de visionnage YouTube

Dans **Abonnements**, clique sur **Activer l’historique YouTube**. Google demande un accès distinct pour l’activité YouTube. Choisis le même compte que pour tes abonnements et une durée de 30 ou 180 jours.

Fauteuil récupère l’historique en arrière-plan et marque les vidéos concernées dans **Vues**. À chaque ouverture, il reprend les opérations en attente et réessaie après les erreurs temporaires. Google autorise un export par jour pendant la durée choisie. Les identifiants et dates sont conservés chiffrés sur ce Mac, avec une clé dans le Trousseau. Dans **Historique YouTube**, **Supprimer l’historique synchronisé** efface cette copie et arrête les mises à jour du profil. Tu peux aussi gérer l’autorisation depuis ton [compte Google](https://myaccount.google.com/connections).

La page **Historique** rassemble les lectures de Fauteuil et les vidéos vues sur YouTube, y compris celles absentes de la bibliothèque. Google fournit la date du visionnage. La position de reprise correspond aux lectures effectuées dans Fauteuil.

Le client OAuth de bureau doit appartenir à un projet où **Data Portability API** est activée. Google exige une validation pour diffuser une application utilisant cette autorisation restreinte. En mode Test, les jetons Google expirent au bout de sept jours. [Configuration Data Portability](https://developers.google.com/data-portability/user-guide/configure-oauth) · [Exigences de validation Google](https://developers.google.com/data-portability/user-guide/overview)

## Préparer une distribution

L’éditeur crée un client de production de type **Application de bureau**, active YouTube Data API et soumet les accès demandés à Google pour validation. Pour distribuer la connexion à l’historique, il active également Data Portability API et soumet son autorisation séparée. [Exigences de mise en production Google](https://developers.google.com/identity/protocols/oauth2/production-readiness/policy-compliance)

Le build accepte le JSON d’un client de bureau via `FAUTEUIL_GOOGLE_OAUTH_FILE`. Pour un build GitHub Actions déclenché manuellement depuis `main`, le secret de dépôt `FAUTEUIL_DESKTOP_CLIENT` peut contenir ce JSON. Il s’agit du client public de l’application de bureau. Les jetons des utilisateurs restent sur leur Mac.

Le build avec `FAUTEUIL_REQUIRE_GOOGLE_CLIENT=1` échoue si le client de bureau manque. L’éditeur utilise ce contrôle avant de préparer les deux archives de distribution.

~~~sh
FAUTEUIL_REQUIRE_GOOGLE_CLIENT=1 FAUTEUIL_GOOGLE_OAUTH_FILE=/chemin/client-bureau.json \
  FAUTEUIL_BUNDLE_RUNTIME=1 ./scripts/build-app.sh universal
~~~

## Sources officielles

- [OAuth pour applications de bureau](https://developers.google.com/identity/protocols/oauth2/native-app)
- [Authentification YouTube Data API](https://developers.google.com/youtube/data/guides/authentication)
- [Abonnements YouTube](https://developers.google.com/youtube/v3/docs/subscriptions/list)
- [Limites de l’API sur les recommandations personnalisées](https://developers.google.com/youtube/data/revision_history)
