<!-- keywords: notification, alerte, rappel, répéter plus tard, lieu, arriver, partir, endroit, pastille, push, géorepérage, urgent, concentration, compte chiffré -->

# Recevoir des rappels

Dayline affiche les rappels de vos tâches sous forme de notifications. Sur l’iPhone, il peut aussi vous rappeler quelque chose à un endroit. Les deux sont désactivés tant que vous ne les activez pas.

## Rappels à une heure

1. Dans l’app web OpenTodo, ajoutez un rappel à la tâche ou définissez vos rappels par défaut. Dans Dayline, vous ne pouvez pas ajouter ni modifier à la main les rappels à une heure.
2. Dans Dayline, ouvrez **Réglages** › **Notifications** et activez **Rappels**.
3. Autorisez les notifications quand le système le demande.

Une fois vos rappels par défaut synchronisés, Dayline ajoute celui qui convient quand vous créez une tâche avec une date ou donnez pour la première fois une date à une tâche. Il y en a un pour les dates avec heure et un pour les dates sans heure. Les rappels que vous avez déjà créés ne changent pas.

Dayline programme les rappels des sept prochains jours à chaque synchronisation. Depuis une notification, vous pouvez terminer la tâche ou demander un nouveau rappel plus tard.

Reporter le rappel ne modifie pas la tâche. Si l’option **Déplacer à demain** est disponible, la confirmer change la date prévue et conserve l’heure.

Désactivez **Afficher les titres des tâches** si d’autres personnes peuvent voir votre écran. Les notifications indiquent alors seulement qu’il y a un rappel et quand la tâche est prévue. Les notifications sur les tâches partagées disent alors seulement « Une tâche partagée ».

## Rappels pendant un mode de concentration

Avec **Notifications urgentes**, les rappels à une heure que vous avez choisie peuvent arriver immédiatement, même pendant un mode de concentration. L’interrupteur se trouve dans **Réglages** › **Notifications**. Il est désactivé au départ, ne vaut que pour cet appareil et ne peut être modifié que si **Rappels** est activé.

- Il concerne les rappels à une heure fixe et ceux qui dépendent d’une date prévue avec une heure.
- Si vous choisissez **Rappeler dans 10 min** ou **Rappeler dans 1 heure** pour un tel rappel, il reste urgent.
- **Demain matin**, les rappels des tâches sans heure, les rappels d’échéance, les rappels à un endroit et les notifications sur les tâches partagées respectent toujours votre mode de concentration.

Si ces notifications sont désactivées pour Dayline dans les réglages du système, l’interrupteur n’a aucun effet.

## Rappels à un endroit

1. Sur votre iPhone ou iPad, ouvrez **Réglages** › **Notifications** et activez **Sur cet appareil** sous **Rappels de lieu**.
2. Autorisez l’accès à la position et choisissez *Toujours*. Avec moins, rien ne peut être surveillé quand Dayline est fermé.
3. Ouvrez une tâche, sélectionnez le signe plus et choisissez **Où** pour ajouter l’endroit.
4. Ajoutez un **Rappel** de la même façon et choisissez **En arrivant** ou **En partant**.

Vous pouvez aussi créer ces rappels sur le Mac. Ils se déclenchent sur votre iPhone.

## Rappels de plusieurs serveurs

Si vous utilisez plusieurs serveurs, les rappels à une heure, y compris ceux que vous avez reportés, peuvent venir de tous, pas seulement du serveur sélectionné.

- Le serveur sélectionné se synchronise comme d’habitude. Pour les rappels, Dayline synchronise les autres quand vous l’ouvrez et quand le système lui permet de s’actualiser en arrière-plan, mais pas en continu. Les modifications en attente pour ces serveurs peuvent alors aussi être envoyées. Cela ne concerne que les comptes sans chiffrement dont la session est toujours ouverte.
- Quand vous ouvrez un rappel, Dayline passe à son serveur. Un travail non enregistré peut l’empêcher, et un compte chiffré doit être déverrouillé avant que la tâche s’ouvre. **Terminer** et reporter fonctionnent sans changer de serveur.
- Le système conserve au maximum 64 notifications programmées pour Dayline. Les rappels de tous les serveurs, y compris ceux que vous avez reportés, partagent cette limite. Les plus lointains s’ajoutent dès qu’il y a de la place.
- Les notifications sur les tâches partagées, les rappels à un endroit et le nombre sur l’icône de l’app viennent uniquement du serveur sélectionné.

## Comptes chiffrés

Si votre compte utilise le chiffrement de bout en bout, déverrouillez-le à chaque démarrage de Dayline. Vous recevez alors des rappels, vous pouvez les reporter et vous voyez le nombre sur l’icône de l’app. Quelques points diffèrent :

- Les notifications n’affichent jamais de titre, de projet, de date prévue, de commentaire ni de nom, même si **Afficher les titres des tâches** est activé. Un rappel n’indique que sa propre heure.
- Tant que le compte n’est pas déverrouillé, aucun nouveau rappel n’est programmé et l’icône de l’app n’affiche aucun nombre. Les rappels déjà programmés peuvent encore arriver, même si vous avez entre-temps terminé la tâche sur un autre appareil. **Terminer** dans une notification ne change rien avant le déverrouillage.
- Tant qu’un autre serveur est sélectionné, votre compte chiffré reste verrouillé. Les rappels programmés après un déverrouillage précédent peuvent encore arriver, sans détails sur la tâche. Ils peuvent subsister jusqu’à ce que vous déverrouilliez à nouveau le compte et que Dayline les ait vérifiés.
- Pour les tâches des projets partagés, la notification ne propose pas **Terminer**, car Dayline vous demande votre accord avant d’envoyer quoi que ce soit aux membres. Terminez ces tâches dans l’app.
- Vous pouvez modifier les dates et les échéances dans Dayline. Les rappels qui en dépendent sont déplacés avec elles.
- Les rappels à un endroit ne se déclenchent pas, même si une tâche en a un. Sinon, le système conserverait les coordonnées de vos lieux.

## Le nombre sur l’icône de l’app

Dans **Réglages** › **Notifications**, activez **Nombre d’Aujourd’hui sur l’icône de l’app**, ou **Nombre d’Aujourd’hui dans le Dock** sur le Mac. Il compte les tâches d’**Aujourd’hui**, y compris celles en retard.

Aucune notification ? Consultez [Résoudre l’absence de notifications](fix-notifications.md).
