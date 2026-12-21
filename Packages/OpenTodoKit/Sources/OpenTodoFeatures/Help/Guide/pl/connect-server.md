<!-- keywords: logowanie, zaloguj się, token api, api token, token, cloudflare, url, adres, konto, http, https, token usługi, wyloguj się, oidc, klucz dostępu, passkey, dostawca tożsamości, pocketid, keycloak, authentik -->

# Połącz się ze swoim serwerem

Potrzebujesz dwóch rzeczy: adresu, pod którym otwierasz OpenTodo w przeglądarce, i tokenu API z aplikacji internetowej OpenTodo.

Jeśli używasz szyfrowania end-to-end, przed zalogowaniem przeczytaj artykuł [Co opuszcza Twoje urządzenie](privacy.md). Do pracy z zaszyfrowanym tekstem używaj aplikacji internetowej OpenTodo.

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

Następnie Dayline wczyta kopię Twoich zadań na to urządzenie. Powtórz te kroki na każdym iPhonie, iPadzie lub Macu. Apple Watch używa konta z Twojego iPhone’a.

## Jeśli serwer chroni Cloudflare Access

Dayline wykrywa zabezpieczenie i pyta, jak je przejść. **Kontynuuj w przeglądarce** otwiera logowanie w przeglądarce. Działa to z każdą metodą logowania Twojego serwera, na przykład Google, GitHub, kluczami dostępu lub własnym dostawcą tożsamości, takim jak PocketID, Authentik czy Keycloak. **Zaloguj się kodem z e-maila** otwiera logowanie w aplikacji, z jednorazowym kodem PIN wysyłanym e-mailem. Jeśli masz token usługi od właściciela serwera, wybierz **Użyj tokenu usługi**. Potem nadal potrzebujesz tokenu OpenTodo.

## Wyloguj się

Wybierz **Wyloguj się…** w sekcji **Ustawienia** › **Konto i serwer**. Twoje zadania zostają na serwerze, a kopia na tym urządzeniu zostaje usunięta. Jeśli niektóre zmiany nie zostały jeszcze wysłane, Dayline najpierw Cię ostrzeże.

Logowanie się nie udaje? Zobacz [Rozwiąż problemy z logowaniem](fix-sign-in.md).
