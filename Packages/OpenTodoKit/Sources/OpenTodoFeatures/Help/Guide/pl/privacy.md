<!-- keywords: dane, śledzenie, analityka, bezpieczeństwo, lokalizacja, kalendarz, szyfrowanie, rodo, gdpr, kto widzi, fraza hasła, klucz odzyskiwania, zaszyfrowane konto -->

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

Przy kilku kontach arkusz udostępniania musi wiedzieć, gdzie może zachować zadanie. Dlatego Dayline przechowuje nazwy Twoich niezaszyfrowanych kont, ich obszary robocze i **Domyślne miejsce nowych zadań** w folderze na tym urządzeniu, który mogą odczytać tylko Dayline i jego rozszerzenia. Gdy Siri pyta, o którą Skrzynkę odbiorczą chodzi, też dostaje te nazwy. W obu przypadkach zaszyfrowane konta nigdy nie są wymieniane z nazwy.

W tym folderze może też czekać zadanie dodane przez Siri lub Skróty. Dzieje się tak, gdy jego konto nie jest otwarte, a Dayline nie zdąży potwierdzić na serwerze, że obszar roboczy nadal istnieje. Tytuł zadania i ewentualny termin pozostają tam wtedy niezaszyfrowane, dopóki zadanie nie zostanie dodane do konta albo nie wylogujesz się z tego konta.

## Zaszyfrowane konta

Jeśli Twoje konto używa szyfrowania end-to-end, Dayline pokazuje zadania dopiero po jego odblokowaniu. Nowa sesja zaczyna się na przykład wtedy, gdy zakończysz Dayline i otworzysz go ponownie albo zmienisz serwer. Dayline nie zapisuje frazy hasła ani klucza odzyskiwania.

- Dayline rozpoznaje zaszyfrowane konto podczas logowania. W każdej nowej sesji odblokowujesz je na tym urządzeniu frazą hasła lub kluczem odzyskiwania z aplikacji internetowej OpenTodo.
- Osobiste tytuły, notatki i nazwy są szyfrowane na urządzeniu przed synchronizacją.
- Wspólne projekty pozostają zwykłym tekstem. Dayline pyta, zanim osobiste treści trafią do wspólnego projektu, i wstrzymuje zmiany, których nie może bezpiecznie wysłać.
- Dayline nie przekazuje tekstu zadań do widżetów ani Spotlight, więc nic z niego nie jest tam zapisywane, indeksowane ani pokazywane w podglądzie. Po odblokowaniu konta widżet **Dzisiaj** dostaje tylko liczbę zadań na liście Dzisiaj. Ta liczba może tam pozostać do końca Twojego dnia, nawet po zamknięciu Dayline. Gdy zachowujesz zadanie z innej aplikacji, pozostaje ono zaszyfrowane na tym urządzeniu, aż Dayline doda je do odblokowanego konta. Wylogowanie usuwa oczekujące zadania. Powiadomienia nigdy nie podają nazwy zadania. Rozpoznawanie szybkiego dodawania na serwerze i wyszukiwanie adresów są wyłączone, a przypomnienia w danym miejscu nie przychodzą.
- Po odblokowaniu konta wyszukiwanie w Dayline znajduje także zaszyfrowane tytuły i notatki. Działają wtedy też Siri, Skróty, Szybki wpis na Macu i Apple Watch, ale nie ze wszystkimi zadaniami. Zegarek nie zapisuje zadań, które pokazuje. To, co dyktujesz, mówisz do Siri lub wpisujesz w skrócie, przechodzi przez system, zanim Dayline może to zaszyfrować. Przy udostępnianiu **Kopiuj tekst** umieszcza tekst w schowku bez szyfrowania. Inne aplikacje mogą go tam odczytać, dopóki nie skopiujesz czegoś innego. Nowe szkice szybkiego dodawania pozostają tylko w pamięci i zostają utracone po zakończeniu sesji.
- Włączanie szyfrowania, przenoszenie do niego istniejących zadań oraz zmiana frazy hasła lub klucza odzyskiwania pozostają w aplikacji internetowej.

## Ograniczenia zaszyfrowanych kont

Te ograniczenia obowiązują także po odblokowaniu konta:

- Widżety pokazują tylko liczbę. Twoje zadania nie pojawiają się w Spotlight, a przypomnienia w danym miejscu się nie włączają.
- Konto nigdy nie pojawia się w sekcji **Połączone listy** i nie można go wybrać w ustawieniu **Domyślne miejsce nowych zadań**.
- Jeśli zmiana samego wspólnego projektu obejmuje też inne projekty, użyj aplikacji internetowej OpenTodo, na przykład aby zarchiwizować projekt z aktywnymi podprojektami. Gdy masz połączenie, nadal możesz przenieść zadanie [bezpośrednio do innego wspólnego projektu](shared-projects.md).
- Aby ukończyć lub pominąć osobiste [powtarzające się zadanie](repeating-tasks.md) z miejscem, użyj aplikacji internetowej OpenTodo.

## Zatrzymaj tekst szybkiego dodawania na urządzeniu

Domyślnie Dayline rozpoznaje daty, priorytety i projekty na tym urządzeniu. Jeśli włączone jest rozpoznawanie na serwerze, wyłącz **Używaj rozpoznawania na serwerze** w sekcji **Ustawienia** › **Szybkie dodawanie**. Tekst zostanie wtedy wysłany dopiero po zachowaniu zadania. Przełącznik **Rozpoznawaj daty, priorytety i #projekty** może pozostać włączony.

## Inne sytuacje, w których coś jest przekazywane

- **Otwórz w Mapach** przekazuje to jedno miejsce do Map Apple.
- **Zgłoś problem** otwiera GitHub w przeglądarce z uzupełnioną wersją aplikacji, rodzajem urządzenia i wersją systemu.
- **Kopiuj diagnostykę** kopiuje szczegóły techniczne do wklejenia. Nie zawierają one tekstu zadań, tokenów ani adresu serwera.

Linki do innych aplikacji w notatkach, komentarzach i źródłach zadań otwierają się tylko wtedy, gdy zezwolisz na daną aplikację. Lista **Linki do innych aplikacji** w sekcji **Ustawienia** › **Prywatność** jest początkowo pusta i synchronizuje się z Twoim kontem. Przed otwarciem linku Dayline pokazuje pełny adres i prosi o potwierdzenie. Możesz wyłączyć to pytanie dla danej aplikacji na tym urządzeniu. Aby Dayline znów pytał, włącz **Pytaj przed otwarciem na tym urządzeniu**. Po usunięciu aplikacji z listy jej linki znów stają się tekstem na wszystkich Twoich urządzeniach.

To samo podsumowanie znajdziesz w sekcji **Ustawienia** › **Prywatność**, z łączem do [polityki prywatności](https://dayline-todo.app/privacy). Ta pomoc jest częścią aplikacji i działa bez połączenia.
