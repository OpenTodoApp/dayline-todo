<!-- keywords: données, suivi, analyse, sécurité, position, calendrier, chiffrement, rgpd, confidentialité, qui peut voir -->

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

## Comptes chiffrés dans la version 1.0

Dayline ne peut pas déverrouiller le texte chiffré. Il affiche un texte de remplacement pour les titres de tâches, notes, noms de projets, noms de sections et noms d’étiquettes protégés. Vous pouvez quand même changer une date ou terminer une tâche si vous en avez l’autorisation.

Dayline ne chiffre pas le nouveau texte avec la clé de votre compte. Cela inclut le texte ajouté hors ligne et synchronisé plus tard. Utilisez l’app web OpenTodo déverrouillée pour le contenu personnel, y compris les copies et les déplacements entre projets partagés et personnels. Les projets partagés utilisent du texte en clair. Si vous ne savez pas si le chiffrement est activé, vérifiez dans l’app web avant de saisir du texte.

## Comptes chiffrés dans la version 1.1

La version 1.1 est en développement et n’est pas encore sortie. La section précédente décrit la version 1.0. Ce qui est prévu pour la 1.1 peut encore changer :

- Dayline reconnaît un compte chiffré lors de la connexion. Vous le déverrouillez sur cet appareil à chaque nouvelle session avec la phrase secrète ou la clé de récupération de l’app web OpenTodo.
- Les titres, notes et noms personnels sont chiffrés sur l’appareil avant la synchronisation.
- Les projets partagés restent en texte clair. Dayline demande avant qu’un contenu personnel n’entre dans un projet partagé et retient les modifications qu’il ne peut pas envoyer en toute sécurité.
- Les widgets, le partage, Spotlight, Siri, l’Apple Watch et les notifications n’affichent aucun contenu d’un compte chiffré, même déverrouillé. La reconnaissance de l’ajout rapide sur le serveur et la recherche d’adresses sont désactivées.
- Activer le chiffrement, y faire passer les tâches existantes et changer la phrase secrète ou la clé de récupération restent dans l’app web.

## Garder le texte de l’ajout rapide sur l’appareil

Désactivez **Reconnaître les dates, priorités et #projets** dans **Réglages** › **Ajout rapide**. Votre texte n’est alors envoyé qu’au moment où vous enregistrez la tâche.

## Autres cas où quelque chose est transmis

- **Ouvrir dans Plans** transmet ce seul lieu à Plans.
- **Signaler un problème** ouvre GitHub dans votre navigateur, avec la version de l’app, le type d’appareil et la version du système déjà remplis.
- **Copier les diagnostics** copie des informations techniques à coller vous-même. Elles ne contiennent ni texte de tâche, ni jeton, ni adresse de serveur.

Vous trouvez le même aperçu dans **Réglages** › **Confidentialité**, avec un lien vers la [politique de confidentialité](https://dayline-todo.app/privacy). Cette aide fait partie de l’app et fonctionne sans connexion.
