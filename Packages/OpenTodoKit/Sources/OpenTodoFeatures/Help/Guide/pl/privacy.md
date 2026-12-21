<!-- keywords: dane, śledzenie, analityka, bezpieczeństwo, lokalizacja, kalendarz, szyfrowanie, rodo, gdpr, kto widzi -->

# Co opuszcza Twoje urządzenie

Dayline komunikuje się z serwerem, z którym się łączysz, i z żadną własną usługą. Nie ma konta Dayline, reklam ani analityki.

## Gdzie są Twoje dane

| Dane | Dokąd trafiają |
| --- | --- |
| Zadania, projekty i komentarze | Twój serwer i to urządzenie |
| To, czego szukasz | Zostaje na tym urządzeniu |
| Tekst szybkiego dodawania podczas pisania | Domyślnie na tym urządzeniu. Na serwerze tylko po włączeniu rozpoznawania na serwerze. |
| Wyszukiwanie adresu | Twój serwer i jego dostawca map |
| Twoje położenie | Zostaje na tym urządzeniu |
| Wydarzenia z kalendarza | Zostają na tym urządzeniu |
| Dane logowania | Pęk kluczy tego urządzenia i Twój serwer |

Jeśli serwer działa za Cloudflare, połączenie przechodzi przez Cloudflare. Osoba prowadząca Twój serwer może mieć dostęp do tego, co jest na nim przechowywane.

## Zaszyfrowane konta w wersji 1.0

Dayline nie może odszyfrować zaszyfrowanego tekstu. W miejscu chronionych tytułów zadań, notatek, nazw projektów, sekcji i etykiet pokazuje symbol zastępczy. Nadal możesz zmienić termin lub ukończyć zadanie, jeśli masz uprawnienia.

Dayline nie szyfruje nowego tekstu kluczem Twojego konta. Dotyczy to także tekstu dodanego offline i zsynchronizowanego później. Do treści osobistych, w tym kopiowania i przenoszenia między wspólnymi i osobistymi projektami, używaj odblokowanej aplikacji internetowej OpenTodo. Wspólne projekty używają zwykłego tekstu. Jeśli nie masz pewności, czy szyfrowanie jest włączone, sprawdź to w aplikacji internetowej przed wpisaniem tekstu.

## Zaszyfrowane konta w wersji 1.1

Wersja 1.1 jest w trakcie tworzenia i nie została jeszcze wydana. Sekcja powyżej opisuje wersję 1.0. Plany dla wersji 1.1 mogą się jeszcze zmienić:

- Dayline rozpoznaje zaszyfrowane konto podczas logowania. W każdej nowej sesji odblokowujesz je na tym urządzeniu frazą hasła lub kluczem odzyskiwania z aplikacji internetowej OpenTodo.
- Osobiste tytuły, notatki i nazwy są szyfrowane na urządzeniu przed synchronizacją.
- Wspólne projekty pozostają zwykłym tekstem. Dayline pyta, zanim osobiste treści trafią do wspólnego projektu, i wstrzymuje zmiany, których nie może bezpiecznie wysłać.
- Widżety, udostępnianie, Spotlight, Siri, Apple Watch i powiadomienia nie pokazują treści z zaszyfrowanego konta, nawet po odblokowaniu. Rozpoznawanie szybkiego dodawania na serwerze i wyszukiwanie adresów są wyłączone.
- Włączanie szyfrowania, przenoszenie do niego istniejących zadań oraz zmiana frazy hasła lub klucza odzyskiwania pozostają w aplikacji internetowej.

## Zatrzymaj tekst szybkiego dodawania na urządzeniu

Wyłącz **Rozpoznawaj daty, priorytety i #projekty** w sekcji **Ustawienia** › **Szybkie dodawanie**. Tekst zostanie wtedy wysłany dopiero po zachowaniu zadania.

## Inne sytuacje, w których coś jest przekazywane

- **Otwórz w Mapach** przekazuje to jedno miejsce do Map Apple.
- **Zgłoś problem** otwiera GitHub w przeglądarce z uzupełnioną wersją aplikacji, rodzajem urządzenia i wersją systemu.
- **Kopiuj diagnostykę** kopiuje szczegóły techniczne do wklejenia. Nie zawierają one tekstu zadań, tokenów ani adresu serwera.

To samo podsumowanie znajdziesz w sekcji **Ustawienia** › **Prywatność**, z łączem do [polityki prywatności](https://dayline-todo.app/privacy). Ta pomoc jest częścią aplikacji i działa bez połączenia.
