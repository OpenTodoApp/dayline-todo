<!-- keywords: échec de connexion, jeton non valide, se reconnecter, expiré, injoignable, cloudflare bloque, session, 401, certificat, ne fonctionne pas, oidc, clé d’identification, passkey, fournisseur d’identité, pocketid, phrase secrète, clé de secours, clé de récupération, déverrouiller, compte chiffré -->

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

Si vous utilisez plusieurs serveurs, un point orange sur la photo de votre compte ou près du nom en haut de la barre latérale peut signaler qu’un autre serveur demande une nouvelle connexion. Ouvrez-y le menu et choisissez le serveur qui porte la mention **Se reconnecter…**. Dayline passe alors à ce serveur et vous demande de vous connecter.

## Les clés d’identification ou votre propre fournisseur ne fonctionnent pas

Choisissez **Continuer dans le navigateur**. Cela fonctionne avec toutes les méthodes de connexion de votre serveur. Les clés d’identification et Google ne fonctionnent pas dans la connexion intégrée à l’app : un fournisseur qui se connecte avec des clés d’identification, comme PocketID, a donc besoin du navigateur. Cloudflare peut ensuite vous demander dans le navigateur de confirmer la connexion.

## La page du navigateur est bloquée

Rechargez la page dans le navigateur. Vous pouvez aussi annuler et choisir **Se connecter avec un code par e-mail**, qui reste dans l’app. Google et les clés d’identification ne fonctionnent que dans le navigateur.

## Cloudflare bloque l’app

Si vous voyez **Cloudflare bloque l’app**, seul le propriétaire du serveur peut corriger cela. Il lui faut une règle qui laisse passer l’API OpenTodo.

## Votre compte utilise le chiffrement de bout en bout

Après la connexion, Dayline demande la phrase secrète ou la clé de secours de l’app web OpenTodo. Il la redemande à chaque nouvelle session et a besoin d’une connexion à votre serveur pour déverrouiller le compte. Voir [Ce qui quitte votre appareil](privacy.md).

Si vous annulez, vos tâches restent masquées. Choisissez **Déverrouiller** pour réessayer. Si vous vous déconnectez, vous perdez les modifications non synchronisées et les projets présents uniquement sur cet appareil. Dayline ne peut pas réinitialiser une phrase secrète oubliée. Utilisez votre clé de secours ou l’app web.

Si le chiffrement a été activé après votre connexion, ou si vous avez utilisé le compte avec une version précédente de Dayline, Dayline peut vous demander de vous reconnecter. Choisissez **Se connecter** dans le message. Ne vous déconnectez pas avant, car les modifications non synchronisées et les projets présents uniquement sur cet appareil seraient perdus. Ne supprimez jamais l’app ni ses données pour contourner le déverrouillage.

Toujours bloqué ? [Obtenir de l’aide](get-support.md).
