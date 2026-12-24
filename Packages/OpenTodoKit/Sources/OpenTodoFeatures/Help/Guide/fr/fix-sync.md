<!-- keywords: pas de synchronisation, problème de synchronisation, bloqué, tâches manquantes, modification refusée, erreur, réessayer, anciennes données, échec, modifications non synchronisées, abandonner les modifications, serveur restauré, sauvegarde, projet partagé disparu, projet protégé -->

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
3. Si **Vérifier la modification non synchronisée** est toujours proposé, sélectionnez cette option. Pour lire la suite d’un texte long, choisissez **Afficher le texte complet**. Avec **Copier le texte**, vous copiez le texte entier sur cet appareil uniquement.
4. Choisissez ensuite **Annuler** pour garder la modification, ou **Abandonner la modification** pour rétablir la dernière valeur synchronisée. L’abandon est définitif et ne retire pas une version déjà partagée.

Si le message propose plutôt **Vérifier les modifications non synchronisées**, suivez les étapes de la section suivante. Toutes les modifications ne peuvent pas être vérifiées. Si la synchronisation reste en pause, [obtenez de l’aide](get-support.md) avant de vous déconnecter ou de supprimer l’app.

Dans ces comptes, les commentaires, les répétitions et les rappels sont aussi synchronisés. Il en va de même pour **Afficher les tâches attribuées à d’autres**, **Terminer les sous-tâches avec la tâche parente** et l’ordre manuel d’**Aujourd’hui** et **À venir**. Certaines modifications ne sont pas encore prises en charge, surtout dans les projets partagés. Dayline ne les enregistre pas. Faites-les dans l’app web OpenTodo. Consultez [Travailler dans des projets partagés](shared-projects.md) et [Répéter une tâche](repeating-tasks.md).

## Modifications non synchronisées liées entre elles

Certaines modifications ne peuvent être abandonnées qu’ensemble, par exemple une tâche créée hors ligne et ses sous-tâches. Dans ce cas, le message propose **Vérifier les modifications non synchronisées**.

1. Choisissez **Vérifier les modifications non synchronisées**. La vérification montre chaque modification en entier et la valeur que chaque champ reprendra. **Afficher le texte complet** ouvre un texte long.
2. Choisissez **Copier toutes les modifications** et collez le texte en lieu sûr. La copie reste sur cet appareil et n’est pas transmise à vos autres appareils. Si la vérification se ferme quand vous changez d’app, rouvrez-la. Rien n’est perdu.
3. Choisissez **Abandonner toutes les modifications** et confirmez. Pour garder les modifications, choisissez **Annuler**.

Dayline abandonne toutes ces modifications ou aucune. Si quelque chose y a changé depuis l’ouverture de la vérification, rien n’est abandonné. Une tâche de la vérification qui n’existe que sur cet appareil est supprimée. L’abandon est définitif et ne change que cet appareil. Il ne supprime rien de ce qui a déjà été partagé. Dayline synchronise ensuite de nouveau et peut proposer d’autres modifications à vérifier.

Depuis la vérification, vous ne pouvez rien envoyer ni approuver, et Dayline n’approuve jamais une modification à votre place. Si une modification dans un projet partagé n’est plus approuvée, copiez-la, abandonnez-la et saisissez-la de nouveau. Dayline vous demande confirmation avant de la partager.

## Projets partagés après la restauration du serveur

Quand un serveur est restauré à partir d’une sauvegarde, votre compte peut perdre l’accès à des projets que d’autres ont partagés avec vous. Dayline supprime alors ces projets de cet appareil. Au-dessus de vos listes, un message l’indique : **Des projets partagés ont été supprimés de cet appareil.**

Le message ne nomme pas les projets. Si vous en avez encore besoin, demandez l’accès au propriétaire du projet ou à celui de votre serveur. **Ignorer** masque seulement le message et ne rétablit pas les projets. Quand vous y aurez de nouveau accès, ils apparaîtront après la prochaine synchronisation. Si vous perdez l’accès pour une autre raison, les projets disparaissent sans ce message.

Il en va autrement des projets qui vous appartenaient et que vous avez partagés. Si Dayline ne peut pas confirmer après la restauration qu’un projet vous appartient toujours, le message indique : **Des projets partagés restent protégés sur cet appareil.** Dayline conserve le projet sur cet appareil sans rien y envoyer ni supprimer, même après avoir choisi **Ignorer**. Vous ne pouvez pas le renvoyer vous-même au serveur. Si le serveur confirme que le projet vous appartient, aucun message n’apparaît.

Si les deux cas se présentent, le message indique : **Certains projets partagés restent protégés sur cet appareil, d’autres ont été supprimés.** Ne vous déconnectez pas et ne supprimez pas l’app tant qu’un projet est protégé. Vous perdriez la copie sur cet appareil.

## Une tâche manque sur un appareil

- Synchronisez les deux appareils, d’abord celui sur lequel vous avez fait la modification.
- Vérifiez que les deux utilisent le même compte et ont ouvert le même espace de travail.
- Regardez dans **Terminées** et dans la **Corbeille**.

## Les modifications arrivent en retard

**Mises à jour en direct** devrait indiquer **Connecté** quand Dayline est ouvert. Sinon, Dayline vérifie toutes les 30 secondes. Certains proxys placés devant un serveur empêchent les mises à jour en direct.

> [!IMPORTANT]
> Ne supprimez pas l’app et ne vous déconnectez pas pour régler un problème de synchronisation tant que des modifications sont en attente. Vous les perdriez.
