# Connecter ton compte Google à Fauteuil

La connexion sert à lire tes abonnements YouTube et à proposer leurs dernières vidéos. Le flux de recommandations personnalisé de YouTube n’est pas exposé à l’API publique.

## Première connexion

1. Dans **Abonnements**, clique sur **Configurer Google…** puis **Activer l’API YouTube dans Google Cloud…**. Crée ou sélectionne ton projet et active l’API.
2. Dans **Google Auth Platform**, configure la présentation de l’application et l’audience. Si ton projet est en mode Test, ajoute ton adresse Google à la liste des utilisateurs test.
3. Dans **Clients**, crée un client de type **Application de bureau** et télécharge son fichier JSON.
4. Dans les réglages de Fauteuil, clique sur **Configurer Google…**, sélectionne le JSON et autorise l’accès en lecture seule à YouTube dans la session sécurisée ouverte par macOS. Fauteuil reprend automatiquement la main après la confirmation.

## Reconnexion

Clique sur **Reconnecter Google** depuis **Abonnements** lorsque Fauteuil indique que l’autorisation a expiré. Ton fichier OAuth reste enregistré dans le Trousseau. Si Fauteuil te demande de **Réimporter la configuration Google…**, sélectionne le même fichier JSON.

Pour un projet de type Externe en mode Test, Google limite à sept jours le jeton de renouvellement utilisé pour les abonnements YouTube. [Expiration des jetons OAuth chez Google](https://developers.google.com/identity/protocols/oauth2#expiration)

Le secret client est conservé dans le trousseau macOS. Le jeton de renouvellement est également dans le trousseau. Le flux d’autorisation utilise PKCE et redirige vers `127.0.0.1` sur le Mac.

## Historique de visionnage YouTube

Dans **Abonnements → Historique YouTube**, sélectionne **Autoriser l’historique YouTube**. Google demande un accès distinct pour l’activité YouTube. Donne accès au compte dont tu suis les chaînes et choisis 30 ou 180 jours pour les mises à jour automatiques.

Fauteuil demande l’archive à Google, associe les visionnages aux identifiants des vidéos et les marque dans **Vues**. Les mises à jour sont automatiques pendant que Fauteuil fonctionne, au plus une fois par jour après le premier export. Les identifiants et dates sont conservés chiffrés sur ce Mac, avec une clé dans le Trousseau. **Supprimer l’historique synchronisé** efface cette copie et arrête les mises à jour du profil. Tu peux aussi gérer l’autorisation depuis ton [compte Google](https://myaccount.google.com/connections).

Le client OAuth de bureau doit appartenir à un projet où **Data Portability API** est activée. Google exige une validation pour diffuser une application utilisant cette autorisation restreinte. En mode Test, les jetons Google expirent au bout de sept jours. [Configuration Data Portability](https://developers.google.com/data-portability/user-guide/configure-oauth) · [Exigences de validation Google](https://developers.google.com/data-portability/user-guide/overview)

## Sources officielles

- [OAuth pour applications de bureau](https://developers.google.com/identity/protocols/oauth2/native-app)
- [Authentification YouTube Data API](https://developers.google.com/youtube/data/guides/authentication)
- [Abonnements YouTube](https://developers.google.com/youtube/v3/docs/subscriptions/list)
- [Limites de l’API sur les recommandations personnalisées](https://developers.google.com/youtube/data/revision_history)
