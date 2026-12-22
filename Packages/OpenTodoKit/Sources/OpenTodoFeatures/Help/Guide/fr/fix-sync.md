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

## Une tâche manque sur un appareil

- Synchronisez les deux appareils, d’abord celui sur lequel vous avez fait la modification.
- Vérifiez que les deux utilisent le même compte et le même **Espace de travail**.
- Regardez dans **Terminées** et dans la **Corbeille**.

## Les modifications arrivent en retard

**Mises à jour en direct** devrait indiquer **Connecté** quand Dayline est ouvert. Sinon, Dayline vérifie toutes les 30 secondes. Certains proxys placés devant un serveur empêchent les mises à jour en direct.

> [!IMPORTANT]
> Ne supprimez pas l’app et ne vous déconnectez pas pour régler un problème de synchronisation tant que des modifications sont en attente. Vous les perdriez.
