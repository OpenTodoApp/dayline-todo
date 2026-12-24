<!-- keywords: données, suivi, analyse, sécurité, position, calendrier, chiffrement, rgpd, confidentialité, qui peut voir, phrase secrète, clé de secours, clé de récupération, compte chiffré -->

# Ce qui quitte votre appareil

Dayline communique avec le serveur que vous connectez, et avec aucun service qui lui serait propre. Il n’y a ni compte Dayline, ni publicité, ni statistiques d’utilisation.

## Où sont vos données

| Données | Destination |
| --- | --- |
| Tâches, projets et commentaires | Votre serveur et cet appareil |
| Ce que vous recherchez | Reste sur cet appareil |
| Le texte de l’ajout rapide pendant la saisie | Sur cet appareil par défaut. Sur votre serveur uniquement si vous y activez la reconnaissance. |
| La recherche d’adresse | Votre serveur et son fournisseur de cartes |
| Votre position | Reste sur cet appareil |
| Les événements du calendrier | Restent sur cet appareil |
| Les informations de connexion | Le trousseau de cet appareil et votre serveur |

Si votre serveur est derrière Cloudflare, la connexion passe par Cloudflare. La personne qui gère votre serveur peut avoir accès à ce qui y est stocké.

Avec plusieurs comptes, la feuille de partage doit savoir où elle peut enregistrer. Pour cela, Dayline conserve les noms de vos comptes non chiffrés, leurs espaces de travail et **Par défaut pour les nouvelles tâches** dans un dossier de cet appareil que seuls Dayline et ses extensions peuvent lire. Quand Siri demande quelle boîte de réception choisir, Siri reçoit aussi ces noms. Les comptes chiffrés ne sont jamais nommés, dans un cas comme dans l’autre.

Une tâche ajoutée avec Siri ou Raccourcis peut elle aussi attendre dans ce dossier. Cela arrive si son compte n’est pas ouvert et que Dayline ne parvient pas à confirmer à temps auprès du serveur que l’espace de travail existe encore. Le titre de la tâche et son éventuelle date y restent alors non chiffrés jusqu’à ce que la tâche soit ajoutée au compte ou que vous vous déconnectiez de ce compte.

## Comptes chiffrés

Si votre compte utilise le chiffrement de bout en bout, Dayline n’affiche vos tâches qu’après le déverrouillage. Une nouvelle session commence, par exemple, lorsque vous quittez puis rouvrez Dayline ou changez de serveur. Dayline n’enregistre ni votre phrase secrète ni votre clé de secours.

- Dayline reconnaît un compte chiffré lors de la connexion. Vous le déverrouillez sur cet appareil à chaque nouvelle session avec la phrase secrète ou la clé de secours de l’app web OpenTodo.
- Les titres, notes et noms personnels sont chiffrés sur l’appareil avant la synchronisation.
- Les projets partagés restent en texte clair. Dayline demande avant qu’un contenu personnel n’entre dans un projet partagé et retient les modifications qu’il ne peut pas envoyer en toute sécurité.
- Dayline ne transmet aucun texte de tâche aux widgets ni à Spotlight. Rien n’y est donc enregistré, indexé ou affiché en aperçu. Le widget **Aujourd’hui** reçoit seulement le nombre de tâches d’Aujourd’hui une fois le compte déverrouillé. Ce nombre peut y rester jusqu’à la fin de votre journée, même si Dayline est fermé. Quand vous enregistrez une tâche depuis une autre app, elle reste chiffrée sur cet appareil jusqu’à ce que Dayline puisse l’ajouter au compte déverrouillé. La déconnexion supprime les tâches en attente. Les notifications ne nomment jamais une tâche. La reconnaissance de l’ajout rapide sur le serveur et la recherche d’adresses sont désactivées, et les rappels à un endroit n’arrivent pas.
- Une fois le compte déverrouillé, la recherche dans Dayline trouve aussi les titres et notes chiffrés. Siri, Raccourcis, la saisie rapide sur le Mac et l’Apple Watch fonctionnent alors aussi, mais pas avec toutes les tâches. La montre n’enregistre pas les tâches qu’elle affiche. Ce que vous dictez, dites à Siri ou mettez dans un raccourci passe par le système avant que Dayline puisse le chiffrer. Lors du partage, **Copier le texte** place le texte non chiffré dans le presse-papiers. D’autres apps peuvent l’y lire jusqu’à ce que vous copiiez autre chose. Les nouveaux brouillons de l’ajout rapide restent uniquement en mémoire et sont perdus à la fin de la session.
- Activer le chiffrement, y faire passer les tâches existantes et changer la phrase secrète ou la clé de secours restent dans l’app web.

## Limites des comptes chiffrés

Ces limites s’appliquent même après le déverrouillage du compte :

- Les widgets n’affichent qu’un nombre. Vos tâches n’apparaissent pas dans Spotlight et les rappels à un endroit ne se déclenchent pas.
- Le compte n’apparaît jamais dans les **Listes combinées** et ne peut pas être choisi sous **Par défaut pour les nouvelles tâches**.
- Si une modification d’un projet partagé lui-même touche aussi d’autres projets, utilisez l’app web OpenTodo, par exemple pour archiver un projet qui contient des sous-projets actifs. Vous pouvez tout de même déplacer une tâche [directement vers un autre projet partagé](shared-projects.md) si vous êtes en ligne.
- Pour terminer ou ignorer une [tâche répétée](repeating-tasks.md) personnelle associée à un lieu, utilisez l’app web OpenTodo.

## Garder le texte de l’ajout rapide sur l’appareil

Par défaut, Dayline reconnaît les dates, priorités et projets sur cet appareil. Si vous avez activé la reconnaissance sur le serveur, désactivez **Utiliser la reconnaissance sur le serveur** dans **Réglages** › **Ajout rapide**. Votre texte n’est alors envoyé qu’au moment où vous enregistrez la tâche. **Reconnaître les dates, priorités et #projets** peut rester activé.

## Autres cas où quelque chose est transmis

- **Ouvrir dans Plans** transmet ce seul lieu à Plans.
- **Signaler un problème** ouvre GitHub dans votre navigateur, avec la version de l’app, le type d’appareil et la version du système déjà remplis.
- **Copier les diagnostics** copie des informations techniques à coller vous-même. Elles ne contiennent ni texte de tâche, ni jeton, ni adresse de serveur.

Les liens vers d’autres apps dans les notes, les commentaires et l’origine des tâches ne s’ouvrent que si vous avez autorisé l’app. La liste **Liens vers d’autres apps**, dans **Réglages** › **Confidentialité**, est vide au départ et se synchronise avec votre compte. Avant d’ouvrir un lien, Dayline affiche son adresse complète et vous demande confirmation. Vous pouvez désactiver cette demande pour une app sur cet appareil. Pour que Dayline demande à nouveau, activez **Demander avant d’ouvrir sur cet appareil**. Si vous retirez une app de la liste, ses liens redeviennent du texte sur tous vos appareils.

Vous trouvez le même aperçu dans **Réglages** › **Confidentialité**, avec un lien vers la [politique de confidentialité](https://dayline-todo.app/privacy). Cette aide fait partie de l’app et fonctionne sans connexion.
