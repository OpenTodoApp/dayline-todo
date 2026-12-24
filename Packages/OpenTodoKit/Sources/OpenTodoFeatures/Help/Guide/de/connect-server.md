<!-- keywords: login, anmelden, api-token, cloudflare, adresse, konto, http, https, service-token, abmelden, oidc, passkey, identitätsanbieter, pocketid, keycloak, authentik, server wechseln, server hinzufügen, kombinierte listen -->

# Server verbinden

Du brauchst zwei Dinge: die Adresse, unter der du OpenTodo im Browser öffnest, und ein API-Token aus der OpenTodo-Web-App.

Wenn du Ende-zu-Ende-Verschlüsselung nutzt, halte die Passphrase oder den Wiederherstellungsschlüssel aus der OpenTodo-Web-App bereit. Dayline fragt nach der Anmeldung und in jeder neuen Sitzung danach. Unter [Was dein Gerät verlässt](privacy.md) steht, was verschlüsselt wird und was mit verschlüsselten Konten nicht verfügbar ist.

## Token erstellen

1. Öffne OpenTodo im Browser.
2. Gehe zu *Einstellungen › Integrationen › API-Tokens*.
3. Erstelle ein Token mit *vollem Zugriff* und kopiere es. Mit einem Token nur zum Lesen lassen sich Änderungen nicht speichern.

## Anmelden

1. Wähle in Dayline **Server verbinden**.
2. Gib die **Serveradresse** ein, zum Beispiel `opentodo.example.com`, und wähle **Weiter**.
3. Füge dein Token unter **API-Token** ein und wähle **Anmelden**.

> [!IMPORTANT]
> Dayline unterstützt `http://` nur im lokalen Netzwerk. Dabei werden dein Token und deine Aufgaben unverschlüsselt übertragen. Verwende möglichst HTTPS. Prüfe bei HTTP vor dem Anmelden die angezeigte Adresse und erlaube die Verbindung nur in einem vertrauenswürdigen Netzwerk. Wenn du zur Eingabe der Adresse zurückgehst, fragt Dayline erneut.

Dayline lädt dann eine Kopie deiner Aufgaben auf dieses Gerät. Wiederhole die Schritte auf jedem iPhone, iPad und Mac. Die Apple Watch nutzt das Konto, das auf deinem iPhone ausgewählt ist.

## Wenn Cloudflare Access deinen Server schützt

Dayline erkennt den Schutz und fragt, wie du Zugang bekommst. **Im Browser fortfahren** öffnet die Anmeldung in deinem Browser. Das klappt mit jeder Anmeldeart deines Servers, etwa Google, GitHub, Passkeys oder einem eigenen Identitätsanbieter wie PocketID, Authentik oder Keycloak. **Mit E-Mail-Code anmelden** öffnet die Anmeldung in der App, für eine Einmal-PIN per E-Mail. Hast du ein Service-Token vom Betreiber des Servers, wähle **Service-Token verwenden**. Danach brauchst du trotzdem dein OpenTodo-Token.

## Mehrere Server verwenden

Öffne auf dem iPhone und iPad **Einstellungen** › **Konto & Server** und wähle **Server hinzufügen …**. Wähle auf dem Mac *Ablage* › **Server hinzufügen …**. Melde dich dann genauso an. Dayline öffnet den neuen Server sofort.

Zum Wechseln nutzt du das Menü mit deinen Servern. Wo du es findest, steht unter [Dich zurechtfinden](find-your-way.md). Ein Serverwechsel gilt für alle Fenster. Nicht synchronisierte Änderungen gehören weiter zu ihrem Server. Sie bleiben auf diesem Gerät, bis Dayline diesen Server synchronisiert, zum Beispiel wenn du ihn wieder auswählst.

Erinnerungen mit Uhrzeit können von allen deinen Servern kommen, egal welcher ausgewählt ist. Sind **Erinnerungen** eingeschaltet und Mitteilungen erlaubt, synchronisiert Dayline auch deine anderen Server, wenn du es öffnest und wenn das System eine Aktualisierung im Hintergrund zulässt, aber nicht laufend. Das gilt nur für Konten ohne Verschlüsselung, bei denen du noch angemeldet bist. Mehr dazu steht unter [An Aufgaben erinnern lassen](reminders.md).

**Server verwalten …** im Menü mit deinen Servern öffnet **Einstellungen** › **Konto & Server** mit allen deinen Servern. Dort kannst du dich erneut anmelden oder einem Server einen eigenen Namen geben. Diese Namen bleiben auf diesem Gerät und ändern nichts auf dem Server.

Unter **Kombinierte Listen** siehst du Aufgaben mehrerer Server zusammen. Auf dem iPhone und iPad öffnest du sie im selben Menü, auf dem Mac unter **Favoriten** in der Seitenleiste oder im Menü *Darstellung*. Dafür brauchst du mindestens zwei Server, und das ausgewählte Konto darf keine Verschlüsselung verwenden. Verschlüsselte Konten erscheinen dort nie. Verlangt ein Server eine neue Anmeldung, bleiben seine Aufgaben verborgen, bis du ihn auswählst und dich erneut anmeldest.

Wähle eine Liste wie „Eingang“ oder „Demnächst“ oder suche nach einer Aufgabe. „Neue Ansicht“ sichert eine Auswahl von Arbeitsbereichen unter einem eigenen Namen. Solange diese Ansicht ausgewählt ist, umfassen Listen und Suche nur diese Arbeitsbereiche. Ansichten bleiben auf diesem Gerät.

Nicht ausgewählte Server sind als „Lokale Kopie“ gekennzeichnet, mit dem Zeitpunkt ihrer letzten Synchronisierung. „Aktualisieren“ liest diese Kopien neu ein, fragt aber die Server nicht ab. Öffnest du eine Aufgabe eines anderen Servers, wechseln alle Fenster zu diesem Server. Er wird dann synchronisiert.

Um eine Aufgabe hinzuzufügen, wähle „Neue Aufgabe“ und dann Server und Arbeitsbereich. Hast du unter **Einstellungen** › **Schnelleingabe** einen **Standard für neue Aufgaben** festgelegt oder wird nur ein Arbeitsbereich angezeigt, öffnet sich die Schnelleingabe direkt dafür. Auch beim Hinzufügen auf einem anderen Server wechseln alle Fenster. Prüfe oben den Server und den Arbeitsbereich, bevor du schreibst. Ändern kannst du sie nur, solange die Schnelleingabe leer ist.

## Abmelden

Um ein Konto zu entfernen, wechsle zu seinem Server und lass wartende Änderungen synchronisieren. Wähle dann **Abmelden …** unter **Einstellungen** › **Konto & Server**. Bei mehreren Servern wählst du dort zuerst den geöffneten in der Liste aus. Nur dieses Konto und seine Kopie auf diesem Gerät werden entfernt. Was bereits auf dem Server ist, bleibt dort, und deine anderen Server bleiben verbunden. Sind noch Änderungen nicht gesendet, warnt dich Dayline vorher.

> [!IMPORTANT]
> Beim Abmelden werden auch Projekte gelöscht, die es nur auf diesem Gerät gibt. Nach einer Wiederherstellung des Servers kann Dayline möglicherweise nicht bestätigen, dass ein Projekt, das dir gehört hat und das du geteilt hast, noch dir gehört. Dann behält Dayline es auf diesem Gerät, ohne darin etwas zu senden oder zu löschen, auch nachdem du die Meldung geschlossen hast. Diese Kopie kann die einzige sein, auch wenn keine Änderungen warten. Siehe [Probleme beim Synchronisieren lösen](fix-sync.md).

Wechselst du zwischen verbundenen Servern, bleibt jede Kopie auf diesem Gerät. Meldest du dich aber mit einem Token eines anderen Kontos erneut an und bestätigst den Wechsel, ersetzt dieses Konto das bisherige. Dayline löscht dann die Kopie des ersetzten Kontos, genau wie beim Abmelden.

Die Anmeldung klappt nicht? Siehe [Probleme bei der Anmeldung lösen](fix-sign-in.md).
