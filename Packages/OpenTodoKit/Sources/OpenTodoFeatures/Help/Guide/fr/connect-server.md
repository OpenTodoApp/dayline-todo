<!-- keywords: connexion, se connecter, jeton d’api, api token, cloudflare, url, adresse, compte, http, https, jeton de service, se déconnecter, oidc, clé d’identification, passkey, fournisseur d’identité, pocketid, keycloak, authentik, changer de serveur, ajouter un serveur, listes combinées -->

# Connecter votre serveur

Il vous faut deux choses : l’adresse avec laquelle vous ouvrez OpenTodo dans un navigateur, et un jeton d’API de l’app web OpenTodo.

Si vous utilisez le chiffrement de bout en bout, gardez à portée de main la phrase secrète ou la clé de secours de l’app web OpenTodo. Dayline la demande après la connexion et à chaque nouvelle session. [Ce qui quitte votre appareil](privacy.md) explique ce qui est chiffré et ce qui n’est pas disponible pour les comptes chiffrés.

## Créer un jeton

1. Ouvrez OpenTodo dans votre navigateur.
2. Allez dans *Settings › Integrations › API tokens*.
3. Créez un jeton avec *Full access* et copiez-le. Un jeton en lecture seule ne peut pas enregistrer vos modifications.

## Se connecter

1. Dans Dayline, choisissez **Connecter un serveur**.
2. Saisissez l’**Adresse du serveur**, par exemple `opentodo.example.com`, puis choisissez **Continuer**.
3. Collez votre jeton sous **Jeton d’API** et choisissez **Se connecter**.

> [!IMPORTANT]
> Dayline n’accepte `http://` que sur les réseaux locaux. HTTP envoie votre jeton et vos tâches sans chiffrement. Utilisez HTTPS dès que possible. Avec HTTP, vérifiez l’adresse sur l’écran du jeton et n’autorisez la connexion que sur un réseau de confiance. Si vous revenez à l’écran de l’adresse, Dayline redemande.

Dayline charge ensuite une copie de vos tâches sur cet appareil. Répétez ces étapes sur chaque iPhone, iPad ou Mac. L’Apple Watch utilise le compte sélectionné sur votre iPhone.

## Si Cloudflare Access protège votre serveur

Dayline détecte la protection et vous demande comment la franchir. **Continuer dans le navigateur** ouvre la connexion dans votre navigateur. Cela fonctionne avec toutes les méthodes de connexion de votre serveur, comme Google, GitHub, les clés d’identification ou votre propre fournisseur d’identité tel que PocketID, Authentik ou Keycloak. **Se connecter avec un code par e-mail** ouvre la connexion dans l’app, avec un code PIN à usage unique envoyé par e-mail. Avec un jeton de service fourni par le propriétaire du serveur, choisissez **Utiliser un jeton de service**. Vous aurez ensuite toujours besoin de votre jeton OpenTodo.

## Utiliser plusieurs serveurs

Sur l’iPhone et l’iPad, ouvrez **Réglages** › **Compte et serveur** et choisissez **Ajouter un serveur…**. Sur le Mac, choisissez *Fichier* › **Ajouter un serveur…**. Connectez-vous ensuite de la même façon. Dayline ouvre aussitôt le nouveau serveur.

Pour changer de serveur, utilisez le menu qui contient vos serveurs. Pour savoir où il se trouve, consultez [Vous repérer dans Dayline](find-your-way.md). Le changement de serveur s’applique à toutes les fenêtres. Les modifications non synchronisées restent associées à leur serveur. Elles restent sur cet appareil jusqu’à ce que Dayline synchronise ce serveur, par exemple lorsque vous le sélectionnez à nouveau.

Les rappels à une heure peuvent venir de tous vos serveurs, quel que soit celui qui est sélectionné. Si **Rappels** est activé et que les notifications sont autorisées, Dayline synchronise aussi vos autres serveurs quand vous l’ouvrez et quand le système lui permet de s’actualiser en arrière-plan, mais pas en continu. Cela ne concerne que les comptes sans chiffrement dont la session est toujours ouverte. Pour en savoir plus, consultez [Recevoir des rappels](reminders.md).

Dans le menu qui contient vos serveurs, **Gérer les serveurs…** ouvre **Réglages** › **Compte et serveur**, où ils figurent tous. Vous pouvez vous y reconnecter ou donner à un serveur un nom de votre choix. Ces noms restent sur cet appareil et ne changent rien sur le serveur.

Les **Listes combinées** réunissent les tâches de plusieurs serveurs. Sur l’iPhone et l’iPad, ouvrez-les depuis ce même menu ; sur le Mac, sous **Favoris** dans la barre latérale ou depuis le menu *Présentation*. Il faut au moins deux serveurs, et le compte sélectionné ne doit pas utiliser le chiffrement. Les comptes chiffrés n’y figurent jamais. Si un serveur demande une nouvelle connexion, ses tâches restent masquées jusqu’à ce que vous le sélectionniez et vous reconnectiez.

Choisissez une liste, comme « Boîte de réception » ou « À venir », ou recherchez une tâche. « Nouvelle vue » enregistre une sélection d’espaces de travail sous le nom de votre choix. Tant que cette vue est sélectionnée, les listes et la recherche se limitent à ces espaces de travail. Les vues restent sur cet appareil.

Les serveurs non sélectionnés portent la mention « Copie locale » et l’heure de leur dernière synchronisation. « Actualiser » relit ces copies sans contacter les serveurs. Lorsque vous ouvrez une tâche d’un autre serveur, toutes les fenêtres passent à ce serveur, qui se synchronise alors.

Pour ajouter une tâche, choisissez « Nouvelle tâche », puis un serveur et un espace de travail. Si vous avez réglé **Par défaut pour les nouvelles tâches** dans **Réglages** › **Ajout rapide** ou si un seul espace de travail est affiché, l’ajout rapide s’y ouvre directement. L’ajout sur un autre serveur change aussi toutes les fenêtres. Avant la saisie, vérifiez le serveur et l’espace de travail indiqués en haut. Vous ne pouvez les modifier que tant que l’ajout rapide est vide.

## Se déconnecter

Pour supprimer un compte, passez à son serveur et laissez les modifications en attente se synchroniser. Choisissez ensuite **Se déconnecter…** dans **Réglages** › **Compte et serveur**. Avec plusieurs serveurs, sélectionnez d’abord dans la liste celui qui est ouvert. Seuls ce compte et sa copie sur cet appareil sont supprimés. Ce qui se trouve déjà sur le serveur y reste et vos autres serveurs restent connectés. Dayline vous prévient d’abord si des modifications n’ont pas encore été envoyées.

> [!IMPORTANT]
> La déconnexion supprime aussi les projets présents uniquement sur cet appareil. Après la restauration du serveur, il se peut que Dayline ne puisse pas confirmer qu’un projet qui vous appartenait et que vous avez partagé vous appartient toujours. Il le conserve alors sur cet appareil sans rien en envoyer ni en supprimer, même après que vous avez ignoré le message. Cette copie peut être la seule, même si aucune modification n’est en attente. Consultez [Résoudre les problèmes de synchronisation](fix-sync.md).

Lorsque vous passez d’un serveur connecté à un autre, chaque copie reste sur cet appareil. En revanche, si vous vous reconnectez avec un jeton d’un autre compte et confirmez le changement, ce compte remplace le compte actuel. Dayline supprime alors la copie du compte remplacé, comme lors d’une déconnexion.

La connexion échoue ? Consultez [Résoudre les problèmes de connexion](fix-sign-in.md).
