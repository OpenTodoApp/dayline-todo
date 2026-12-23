<!-- keywords: pas de synchronisation, problème de synchronisation, bloqué, tâches manquantes, modification refusée, erreur, réessayer, anciennes données, échec -->

# Résoudre les problèmes de synchronisation

Quand quelque chose n’est pas synchronisé, Dayline affiche un message au-dessus de votre liste. Commencez par l’état dans les réglages.

## Vérifier l’état

1. Ouvrez **Réglages** › **Synchronisation**.
2. Regardez **État** et **Dernier problème**.
3. Choisissez **Synchroniser maintenant**.

| État | Que faire |
| --- | --- |
| **Hors ligne** | Connectez-vous à Internet. Vos modifications sont conservées. |
| **Serveur injoignable** | Vérifiez si OpenTodo s’ouvre dans votre navigateur. Dayline continue d’essayer. |
| **En attente de connexion** | [Reconnectez-vous](fix-sign-in.md). |
| **Non synchronisé** | Choisissez **Réessayer les modifications échouées**. |

## La version du serveur est trop ancienne

Dayline revérifie la version d’OpenTodo quand vous vous reconnectez. Si le serveur indique une version antérieure à 1.6.0, vos modifications en attente restent sur cet appareil. Demandez au propriétaire du serveur de mettre OpenTodo à jour, puis choisissez **Réessayer** dans le message ou **Synchroniser maintenant** dans les réglages.

## Changement de nom non synchronisé

Si un projet, une section ou une étiquette a désormais un nom chiffré, Dayline garde le nom du serveur. Choisissez **Afficher…**, puis **Copier le nom**. Vous pouvez coller votre modification dans l’app web OpenTodo déverrouillée.

## Le serveur a refusé une modification

Cela peut arriver quand votre rôle dans un projet partagé a changé. Ouvrez le message pour comparer votre modification avec la version du serveur. Copiez ce dont vous avez besoin, puis choisissez **Garder la version du serveur…**.

## La synchronisation chiffrée est en pause

Cela concerne les comptes avec chiffrement de bout en bout. Si Dayline ne peut pas envoyer une modification, l’app cesse d’envoyer les modifications de tout le compte et **Synchronisation chiffrée en pause** apparaît en bas. Vos modifications restent sur cet appareil. Si la cause est une ancienne modification que la synchronisation chiffrée ne prend pas en charge, Dayline peut encore recevoir des modifications du serveur. Pour d’autres causes, ce n’est pas toujours possible.

1. Lisez la raison dans le message. S’il s’agit de l’accès au projet, vérifiez votre rôle dans l’app web OpenTodo. Si une modification est trop volumineuse, raccourcissez le titre ou les notes de la tâche.
2. Choisissez **Réessayer**.
3. Si **Vérifier la modification non synchronisée** est toujours proposé, copiez d’abord le texte complet depuis la tâche. La vérification n’en montre parfois que le début.
4. Choisissez ensuite **Annuler** pour garder la modification, ou **Abandonner la modification** pour rétablir la dernière valeur synchronisée. L’abandon est définitif et ne retire pas une version déjà partagée.

Toutes les modifications ne peuvent pas être vérifiées. Si la synchronisation reste en pause, [obtenez de l’aide](get-support.md) avant de vous déconnecter ou de supprimer l’app.

Dans ces comptes, certaines commandes sont absentes ou désactivées, car la synchronisation chiffrée ne les prend pas encore en charge. Utilisez l’app web OpenTodo pour écrire des commentaires, modifier des rappels, définir des répétitions et terminer ou ignorer des tâches répétées. Dans Dayline, vous ne pouvez pas non plus modifier **Afficher les tâches attribuées à d’autres**, **Terminer les sous-tâches avec la tâche parente** ni l’ordre manuel d’**Aujourd’hui** et **À venir**.

## Une tâche manque sur un appareil

- Synchronisez les deux appareils, d’abord celui sur lequel vous avez fait la modification.
- Vérifiez que les deux utilisent le même compte et le même **Espace de travail**.
- Regardez dans **Terminées** et dans la **Corbeille**.

## Les modifications arrivent en retard

**Mises à jour en direct** devrait indiquer **Connecté** quand Dayline est ouvert. Sinon, Dayline vérifie toutes les 30 secondes. Certains proxys placés devant un serveur empêchent les mises à jour en direct.

> [!IMPORTANT]
> Ne supprimez pas l’app et ne vous déconnectez pas pour régler un problème de synchronisation tant que des modifications sont en attente. Vous les perdriez.
