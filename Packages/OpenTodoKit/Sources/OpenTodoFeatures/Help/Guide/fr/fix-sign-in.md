<!-- keywords: échec de connexion, jeton non valide, se reconnecter, expiré, injoignable, cloudflare bloque, session, 401, certificat, ne fonctionne pas, oidc, clé d’identification, passkey, fournisseur d’identité, pocketid -->

# Résoudre les problèmes de connexion

La plupart des problèmes viennent de l’adresse, du jeton ou d’une connexion Cloudflare expirée. Vos tâches et vos modifications non envoyées restent sur l’appareil pendant que vous corrigez le problème.

## Dayline ne trouve pas le serveur

1. Ouvrez la même adresse dans le navigateur de cet appareil.
2. Si elle ne se charge pas non plus, le problème vient du serveur ou de votre réseau.
3. Vérifiez l’adresse dans Dayline. Les serveurs publics nécessitent `https://`.
4. Pour un serveur à la maison, connectez-vous au réseau de votre domicile et autorisez Dayline à utiliser le réseau local dans les réglages du système.

## Le jeton ne fonctionne pas

Copiez de nouveau le jeton, sans espace avant ni après. Si Dayline indique **Ce jeton ne peut pas synchroniser**, créez-en un nouveau dans l’app web OpenTodo avec *Full access* pour tous les espaces de travail.

## Dayline vous demande de vous reconnecter

Avec Cloudflare Access, votre connexion expire après une durée fixée par le propriétaire du serveur. Choisissez **Se connecter** dans le message et reconnectez-vous. Les modifications faites entre-temps sont envoyées ensuite.

## Les clés d’identification ou votre propre fournisseur ne fonctionnent pas

Choisissez **Continuer dans le navigateur**. Cela fonctionne avec toutes les méthodes de connexion de votre serveur. Les clés d’identification et Google ne fonctionnent pas dans la connexion intégrée à l’app : un fournisseur qui se connecte avec des clés d’identification, comme PocketID, a donc besoin du navigateur. Cloudflare peut ensuite vous demander dans le navigateur de confirmer la connexion.

## La page du navigateur est bloquée

Rechargez la page dans le navigateur. Vous pouvez aussi annuler et choisir **Se connecter avec un code par e-mail**, qui reste dans l’app. Google et les clés d’identification ne fonctionnent que dans le navigateur.

## Cloudflare bloque l’app

Si vous voyez **Cloudflare bloque l’app**, seul le propriétaire du serveur peut corriger cela. Il lui faut une règle qui laisse passer l’API OpenTodo.

## Votre compte utilise le chiffrement de bout en bout

La version 1.0 vous connecte, mais affiche un texte de remplacement pour le texte chiffré. Voir [Ce qui quitte votre appareil](privacy.md).

La version 1.1 est en développement et n’est pas encore sortie. Il est prévu qu’elle demande, après la connexion, la phrase secrète ou la clé de récupération de l’app web OpenTodo. Si vous annulez, vous pouvez réessayer ou vous déconnecter. Dayline ne peut pas réinitialiser une phrase secrète oubliée. Utilisez votre clé de récupération ou l’app web.

Si vous avez utilisé un compte chiffré avec une version précédente, laissez les modifications en attente se synchroniser avant de vous déconnecter puis de vous reconnecter. Ne supprimez jamais l’app ni ses données pour contourner le déverrouillage.

Toujours bloqué ? [Obtenir de l’aide](get-support.md).
