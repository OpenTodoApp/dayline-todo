<!-- keywords: logowanie nieudane, nieprawidłowy token, zaloguj się ponownie, wygasło, nieosiągalny, cloudflare blokuje, sesja, 401, certyfikat, nie działa, oidc, klucz dostępu, passkey, dostawca tożsamości, pocketid -->

# Rozwiąż problemy z logowaniem

Większość problemów wynika z adresu, tokenu lub wygasłego logowania Cloudflare. Gdy je rozwiązujesz, Twoje zadania i niewysłane zmiany pozostają na urządzeniu.

## Dayline nie znajduje serwera

1. Otwórz ten sam adres w przeglądarce tego urządzenia.
2. Jeśli tam też się nie wczytuje, problem leży po stronie serwera lub Twojej sieci.
3. Sprawdź adres w Dayline. Serwery publiczne wymagają `https://`.
4. W przypadku serwera w domu połącz się z siecią domową i zezwól Dayline na korzystanie z sieci lokalnej w ustawieniach systemu.

## Token nie działa

Skopiuj token jeszcze raz, bez spacji przed nim ani po nim. Jeśli Dayline pokazuje **Ten token nie może synchronizować**, utwórz w aplikacji internetowej OpenTodo nowy token z dostępem *Full access* do wszystkich obszarów roboczych.

## Dayline prosi o ponowne zalogowanie

Przy Cloudflare Access logowanie wygasa po czasie ustalonym przez właściciela serwera. Wybierz **Zaloguj się** w komunikacie i zaloguj się jeszcze raz. Zmiany wprowadzone w międzyczasie zostaną potem wysłane.

## Klucze dostępu lub własny dostawca nie działają

Wybierz **Kontynuuj w przeglądarce**. Działa to z każdą metodą logowania Twojego serwera. Klucze dostępu i Google nie działają przy logowaniu w aplikacji, więc dostawca logujący kluczami dostępu, taki jak PocketID, wymaga przeglądarki. Cloudflare może potem poprosić w przeglądarce o potwierdzenie logowania.

## Strona w przeglądarce się zawiesiła

Wczytaj stronę ponownie w przeglądarce. Możesz też anulować i wybrać **Zaloguj się kodem z e-maila**, co działa w aplikacji. Google i klucze dostępu działają tylko w przeglądarce.

## Cloudflare blokuje aplikację

Jeśli widzisz **Cloudflare blokuje aplikację**, naprawić to może tylko właściciel serwera. Potrzebuje reguły, która przepuszcza API OpenTodo.

## Twoje konto używa szyfrowania end-to-end

Wersja 1.0 loguje, ale w miejscu zaszyfrowanego tekstu pokazuje symbol zastępczy. Zobacz [Co opuszcza Twoje urządzenie](privacy.md).

Wersja 1.1 jest w trakcie tworzenia i nie została jeszcze wydana. Zgodnie z planem po zalogowaniu poprosi o frazę hasła lub klucz odzyskiwania z aplikacji internetowej OpenTodo. Jeśli anulujesz, możesz spróbować ponownie lub się wylogować. Dayline nie może zresetować zapomnianej frazy hasła. Użyj klucza odzyskiwania lub aplikacji internetowej.

Jeśli zaszyfrowane konto było używane we wcześniejszej wersji, przed wylogowaniem i ponownym zalogowaniem poczekaj, aż oczekujące zmiany się zsynchronizują. Nigdy nie usuwaj aplikacji ani jej danych, aby pominąć odblokowanie.

Nadal nie działa? [Uzyskaj pomoc](get-support.md).
