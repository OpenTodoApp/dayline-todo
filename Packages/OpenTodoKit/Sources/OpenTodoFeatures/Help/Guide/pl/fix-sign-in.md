<!-- keywords: logowanie nieudane, nieprawidłowy token, zaloguj się ponownie, wygasło, nieosiągalny, cloudflare blokuje, sesja, 401, certyfikat, nie działa, oidc, klucz dostępu, passkey, dostawca tożsamości, pocketid, fraza hasła, klucz odzyskiwania, odblokuj, zaszyfrowane konto -->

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

Jeśli używasz kilku serwerów, pomarańczowa kropka na zdjęciu konta lub obok nazwy na górze paska bocznego może oznaczać, że ponownego logowania wymaga inny serwer. Otwórz tam menu i wybierz serwer oznaczony **Zaloguj się ponownie…**. Dayline przełączy się na niego i poprosi o zalogowanie.

## Klucze dostępu lub własny dostawca nie działają

Wybierz **Kontynuuj w przeglądarce**. Działa to z każdą metodą logowania Twojego serwera. Klucze dostępu i Google nie działają przy logowaniu w aplikacji, więc dostawca logujący kluczami dostępu, taki jak PocketID, wymaga przeglądarki. Cloudflare może potem poprosić w przeglądarce o potwierdzenie logowania.

## Strona w przeglądarce się zawiesiła

Wczytaj stronę ponownie w przeglądarce. Możesz też anulować i wybrać **Zaloguj się kodem z e-maila**, co działa w aplikacji. Google i klucze dostępu działają tylko w przeglądarce.

## Cloudflare blokuje aplikację

Jeśli widzisz **Cloudflare blokuje aplikację**, naprawić to może tylko właściciel serwera. Potrzebuje reguły, która przepuszcza API OpenTodo.

## Twoje konto używa szyfrowania end-to-end

Po zalogowaniu Dayline prosi o frazę hasła lub klucz odzyskiwania z aplikacji internetowej OpenTodo. Prosi o nie ponownie w każdej nowej sesji, a do odblokowania konta potrzebuje połączenia z Twoim serwerem. Zobacz [Co opuszcza Twoje urządzenie](privacy.md).

Jeśli anulujesz, zadania pozostaną ukryte. Wybierz **Odblokuj**, aby spróbować ponownie. Jeśli zamiast tego się wylogujesz, utracisz niezsynchronizowane zmiany i projekty istniejące tylko na tym urządzeniu. Dayline nie może zresetować zapomnianej frazy hasła. Użyj klucza odzyskiwania lub aplikacji internetowej.

Jeśli szyfrowanie włączono już po zalogowaniu albo konto było używane we wcześniejszej wersji Dayline, Dayline może poprosić o ponowne zalogowanie. Wybierz **Zaloguj się** w komunikacie. Nie wylogowuj się wcześniej, bo niezsynchronizowane zmiany i projekty istniejące tylko na tym urządzeniu zostaną utracone. Nigdy nie usuwaj aplikacji ani jej danych, aby pominąć odblokowanie.

Nadal nie działa? [Uzyskaj pomoc](get-support.md).
