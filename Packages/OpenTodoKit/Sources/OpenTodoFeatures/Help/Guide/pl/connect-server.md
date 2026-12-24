<!-- keywords: logowanie, zaloguj się, token api, api token, token, cloudflare, url, adres, konto, http, https, token usługi, wyloguj się, oidc, klucz dostępu, passkey, dostawca tożsamości, pocketid, keycloak, authentik, zmiana serwera, dodaj serwer, połączone listy -->

# Połącz się ze swoim serwerem

Potrzebujesz dwóch rzeczy: adresu, pod którym otwierasz OpenTodo w przeglądarce, i tokenu API z aplikacji internetowej OpenTodo.

Jeśli używasz szyfrowania end-to-end, przygotuj frazę hasła lub klucz odzyskiwania z aplikacji internetowej OpenTodo. Dayline prosi o nie po zalogowaniu i w każdej nowej sesji. Artykuł [Co opuszcza Twoje urządzenie](privacy.md) wyjaśnia, co jest szyfrowane i co jest niedostępne dla zaszyfrowanych kont.

## Utwórz token

1. Otwórz OpenTodo w przeglądarce.
2. Przejdź do *Settings › Integrations › API tokens*.
3. Utwórz token z dostępem *Full access* i skopiuj go. Token tylko do odczytu nie może zachować Twoich zmian.

## Zaloguj się

1. W Dayline wybierz **Połącz z serwerem**.
2. Wpisz **Adres serwera**, na przykład `opentodo.example.com`, i wybierz **Dalej**.
3. Wklej token w polu **Token API** i wybierz **Zaloguj się**.

> [!IMPORTANT]
> Dayline obsługuje `http://` tylko w sieciach lokalnych. HTTP przesyła Twój token i zadania bez szyfrowania. W miarę możliwości używaj HTTPS. W przypadku HTTP sprawdź adres na ekranie tokenu i zezwalaj na połączenie tylko w zaufanej sieci. Jeśli wrócisz do ekranu adresu, Dayline zapyta ponownie.

Następnie Dayline wczyta kopię Twoich zadań na to urządzenie. Powtórz te kroki na każdym iPhonie, iPadzie lub Macu. Apple Watch używa konta wybranego na Twoim iPhonie.

## Jeśli serwer chroni Cloudflare Access

Dayline wykrywa zabezpieczenie i pyta, jak je przejść. **Kontynuuj w przeglądarce** otwiera logowanie w przeglądarce. Działa to z każdą metodą logowania Twojego serwera, na przykład Google, GitHub, kluczami dostępu lub własnym dostawcą tożsamości, takim jak PocketID, Authentik czy Keycloak. **Zaloguj się kodem z e-maila** otwiera logowanie w aplikacji, z jednorazowym kodem PIN wysyłanym e-mailem. Jeśli masz token usługi od właściciela serwera, wybierz **Użyj tokenu usługi**. Potem nadal potrzebujesz tokenu OpenTodo.

## Używaj kilku serwerów

Na iPhonie i iPadzie otwórz **Ustawienia** › **Konto i serwer** i wybierz **Dodaj serwer…**. Na Macu wybierz *Plik* › **Dodaj serwer…**. Następnie zaloguj się w ten sam sposób. Dayline od razu otworzy nowy serwer.

Aby zmienić serwer, użyj menu ze swoimi serwerami. Gdzie je znaleźć, przeczytasz w artykule [Jak się poruszać](find-your-way.md). Zmiana serwera obejmuje wszystkie okna. Niezsynchronizowane zmiany nadal należą do swojego serwera. Pozostają na tym urządzeniu, dopóki Dayline nie zsynchronizuje tego serwera, na przykład gdy ponownie go wybierzesz.

Przypomnienia o określonej godzinie mogą pochodzić ze wszystkich Twoich serwerów, niezależnie od tego, który jest wybrany. Jeśli **Przypomnienia** są włączone, a powiadomienia dozwolone, Dayline synchronizuje też pozostałe serwery, gdy go otwierasz i gdy system pozwala mu odświeżyć się w tle, ale nie bez przerwy. Dotyczy to tylko zalogowanych kont bez szyfrowania. Więcej informacji zawiera artykuł [Otrzymuj przypomnienia](reminders.md).

Polecenie **Zarządzaj serwerami…** w menu z Twoimi serwerami otwiera sekcję **Ustawienia** › **Konto i serwer**, w której są one wszystkie. Tam możesz zalogować się ponownie lub nadać serwerowi własną nazwę. Te nazwy pozostają na tym urządzeniu i niczego nie zmieniają na serwerze.

**Połączone listy** pokazują razem zadania z kilku serwerów. Na iPhonie i iPadzie otworzysz je w tym samym menu, a na Macu w sekcji **Ulubione** na pasku bocznym lub w menu *Widok*. Potrzebujesz co najmniej dwóch serwerów, a wybrane konto nie może używać szyfrowania. Zaszyfrowane konta nigdy się tam nie pojawiają. Jeśli serwer wymaga ponownego logowania, jego zadania pozostają ukryte, dopóki go nie wybierzesz i nie zalogujesz się ponownie.

Wybierz listę, na przykład „Skrzynka odbiorcza” lub „Nadchodzące”, albo znajdź zadanie. „Nowy widok” zachowuje wybrane obszary robocze pod Twoją własną nazwą. Gdy ten widok jest wybrany, listy i wyszukiwanie obejmują tylko te obszary robocze. Widoki pozostają na tym urządzeniu.

Serwery, które nie są wybrane, mają oznaczenie „Kopia lokalna” i czas ostatniej synchronizacji. „Odśwież” ponownie odczytuje te kopie, ale nie łączy się z serwerami. Gdy otworzysz zadanie z innego serwera, wszystkie okna przełączą się na ten serwer, a on zacznie się synchronizować.

Aby dodać zadanie, wybierz „Nowe zadanie”, a potem serwer i obszar roboczy. Jeśli w sekcji **Ustawienia** › **Szybkie dodawanie** masz ustawione **Domyślne miejsce nowych zadań** lub widać tylko jeden obszar roboczy, szybkie dodawanie otworzy się od razu w tym miejscu. Dodawanie na innym serwerze także przełącza wszystkie okna. Zanim zaczniesz pisać, sprawdź u góry serwer i obszar roboczy. Możesz je zmienić tylko wtedy, gdy szybkie dodawanie jest puste.

## Wyloguj się

Aby usunąć konto, przejdź na jego serwer i poczekaj na synchronizację oczekujących zmian. Następnie wybierz **Wyloguj się…** w sekcji **Ustawienia** › **Konto i serwer**. Jeśli masz kilka serwerów, najpierw wybierz tam na liście ten, który jest otwarty. Usunięte zostaną tylko to konto i jego kopia na tym urządzeniu. To, co jest już na serwerze, tam pozostaje, a pozostałe serwery są nadal połączone. Jeśli niektóre zmiany nie zostały jeszcze wysłane, Dayline najpierw Cię ostrzeże.

> [!IMPORTANT]
> Wylogowanie usuwa też projekty istniejące tylko na tym urządzeniu. Po przywróceniu serwera Dayline może nie być w stanie potwierdzić, że projekt, który należał do Ciebie i został przez Ciebie udostępniony, nadal należy do Ciebie. Przechowuje go wtedy na tym urządzeniu i niczego w nim nie wysyła ani nie usuwa, nawet po zamknięciu komunikatu. Ta kopia może być jedyna, nawet jeśli żadne zmiany nie czekają na wysłanie. Zobacz [Rozwiąż problemy z synchronizacją](fix-sync.md).

Gdy przełączasz się między połączonymi serwerami, każda kopia pozostaje na tym urządzeniu. Jeśli jednak zalogujesz się ponownie z tokenem innego konta i potwierdzisz zmianę, to konto zastąpi bieżące. Dayline usunie wtedy kopię zastąpionego konta, tak jak przy wylogowaniu.

Logowanie się nie udaje? Zobacz [Rozwiąż problemy z logowaniem](fix-sign-in.md).
