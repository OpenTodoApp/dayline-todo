<!-- keywords: nie synchronizuje, problem z synchronizacją, zawieszone, brakujące zadania, odrzucona zmiana, błąd, ponów, stare dane, nieudane, niezsynchronizowane zmiany, odrzucanie zmian, przywrócony serwer, kopia zapasowa, brak wspólnego projektu, chroniony projekt -->

# Rozwiąż problemy z synchronizacją

Gdy coś nie jest zsynchronizowane, Dayline pokazuje komunikat nad listą. Zacznij od stanu w ustawieniach.

## Sprawdź stan

1. Otwórz **Ustawienia** › **Synchronizacja**.
2. Spójrz na **Stan** i **Ostatni problem**.
3. Wybierz **Synchronizuj teraz**.

| Stan | Co zrobić |
| --- | --- |
| **Offline** | Połącz się z internetem. Twoje zmiany są zachowane. |
| **Serwer nieosiągalny** | Sprawdź, czy OpenTodo otwiera się w przeglądarce. Dayline próbuje dalej. |
| **Oczekiwanie na zalogowanie** | [Zaloguj się ponownie](fix-sign-in.md). |
| **Niezsynchronizowane** | Wybierz **Ponów nieudane zmiany**. |

## Wersja serwera jest za stara

Dayline ponownie sprawdza wersję OpenTodo po ponownym połączeniu. Jeśli serwer zgłasza wersję starszą niż 1.6.0, oczekujące zmiany zostają na tym urządzeniu. Poproś właściciela serwera o uaktualnienie OpenTodo, a potem wybierz **Ponów** w komunikacie lub **Synchronizuj teraz** w Ustawieniach.

## Zmiana nazwy nie została zsynchronizowana

Jeśli projekt, sekcja lub etykieta ma teraz zaszyfrowaną nazwę, Dayline zachowuje nazwę z serwera. Wybierz **Pokaż…**, a potem **Kopiuj nazwę**. Swoją zmianę możesz wkleić w odblokowanej aplikacji internetowej OpenTodo.

## Serwer odrzucił zmianę

Może się tak zdarzyć, gdy zmieniła się Twoja rola we wspólnym projekcie. Otwórz komunikat, aby porównać swoją zmianę z wersją serwera. Skopiuj wszystko, czego potrzebujesz, a potem wybierz **Zachowaj wersję serwera…**.

## Szyfrowana synchronizacja jest wstrzymana

Dotyczy to kont z szyfrowaniem end-to-end. Jeśli Dayline nie może wysłać zmiany, przestaje wysyłać zmiany z całego konta, a na dole pojawia się **Wstrzymano szyfrowaną synchronizację**. Twoje zmiany zostają na tym urządzeniu. Jeśli przyczyną jest starsza zmiana, której szyfrowana synchronizacja nie obsługuje, Dayline nadal może odbierać zmiany z serwera. Przy innych przyczynach nie zawsze jest to możliwe.

1. Przeczytaj powód w komunikacie. Jeśli chodzi o dostęp do projektu, sprawdź swoją rolę w aplikacji internetowej OpenTodo. Jeśli zmiana jest za duża, skróć tytuł lub notatki zadania.
2. Wybierz **Spróbuj ponownie**.
3. Jeśli nadal widzisz **Przejrzyj niezsynchronizowaną zmianę**, wybierz tę opcję. Aby przeczytać resztę długiego tekstu, wybierz **Pokaż pełny tekst**. Opcja **Kopiuj tekst** kopiuje cały tekst tylko na tym urządzeniu.
4. W podglądzie wybierz **Anuluj**, aby zachować zmianę, lub **Odrzuć zmianę**, aby przywrócić ostatnią zsynchronizowaną wartość. Odrzucenia nie można cofnąć i nie usuwa ono wersji, która została już udostępniona.

Jeśli komunikat proponuje zamiast tego **Przejrzyj niezsynchronizowane zmiany**, wykonaj kroki z następnej części. Nie każdą zmianę można przejrzeć. Jeśli synchronizacja pozostaje wstrzymana, [uzyskaj pomoc](get-support.md), zanim się wylogujesz lub usuniesz aplikację.

Na tych kontach synchronizują się też komentarze, powtarzanie i przypomnienia. To samo dotyczy opcji **Pokazuj zadania przypisane innym osobom** i **Ukończ podzadania z zadaniem nadrzędnym** oraz ręcznej kolejności na listach **Dzisiaj** i **Nadchodzące**. Niektóre zmiany nie są jeszcze obsługiwane, głównie we wspólnych projektach. Dayline ich nie zapisuje. Wprowadź je w aplikacji internetowej OpenTodo. Zobacz [Pracuj we wspólnych projektach](shared-projects.md) i [Powtarzaj zadanie](repeating-tasks.md).

## Niezsynchronizowane zmiany powiązane ze sobą

Niektóre zmiany można odrzucić tylko razem, na przykład zadanie utworzone offline i jego podzadania. Wtedy komunikat proponuje **Przejrzyj niezsynchronizowane zmiany**.

1. Wybierz **Przejrzyj niezsynchronizowane zmiany**. Podgląd pokazuje każdą zmianę w całości oraz wartość, do której wróci każde pole. **Pokaż pełny tekst** otwiera długi tekst.
2. Wybierz **Kopiuj wszystkie zmiany** i wklej tekst w bezpieczne miejsce. Kopia zostaje na tym urządzeniu i nie trafia na inne Twoje urządzenia. Jeśli podgląd zamknie się po przejściu do innej aplikacji, otwórz go ponownie. Nic nie zginie.
3. Wybierz **Odrzuć wszystkie zmiany** i potwierdź. Aby zachować zmiany, wybierz **Anuluj**.

Dayline odrzuca te zmiany wszystkie naraz albo wcale. Jeśli coś się w nich zmieniło od otwarcia podglądu, nic nie zostanie odrzucone. Zadanie z podglądu, które istnieje tylko na tym urządzeniu, zostanie usunięte. Odrzucenia nie można cofnąć i zmienia ono tylko to urządzenie. Nie usuwa niczego, co zostało już udostępnione. Potem Dayline synchronizuje ponownie i może zaproponować kolejne zmiany do przejrzenia.

W podglądzie nie można niczego wysłać ani zatwierdzić, a Dayline nigdy nie zatwierdza zmian za Ciebie. Jeśli zmiana we wspólnym projekcie nie jest już zatwierdzona, skopiuj ją, odrzuć i wprowadź ponownie. Dayline zapyta, zanim ją udostępni.

## Wspólne projekty po przywróceniu serwera

Gdy serwer zostanie przywrócony z kopii zapasowej, Twoje konto może stracić dostęp do projektów udostępnionych Ci przez inne osoby. Dayline usuwa wtedy te projekty z tego urządzenia. Nad listami pojawia się komunikat: **Wspólne projekty zostały usunięte z tego urządzenia.**

Komunikat nie podaje nazw projektów. Jeśli nadal ich potrzebujesz, poproś o dostęp właściciela projektu lub serwera. **Zamknij** tylko ukrywa komunikat i nie przywraca projektów. Gdy znów uzyskasz dostęp, pojawią się po następnej synchronizacji. Jeśli stracisz dostęp z innego powodu, projekty znikną bez tego komunikatu.

Inaczej jest z projektami, które należały do Ciebie i zostały przez Ciebie udostępnione. Jeśli po przywróceniu Dayline nie może potwierdzić, że projekt nadal należy do Ciebie, komunikat brzmi: **Wspólne projekty pozostają chronione na tym urządzeniu.** Dayline przechowuje projekt na tym urządzeniu i niczego w nim nie wysyła ani nie usuwa, nawet gdy wybierzesz **Zamknij**. Nie możesz samodzielnie wysłać go ponownie na serwer. Jeśli serwer potwierdzi, że projekt należy do Ciebie, komunikat się nie pojawi.

Jeśli zachodzą oba przypadki, komunikat brzmi: **Niektóre wspólne projekty pozostają chronione na tym urządzeniu, inne zostały usunięte.** Nie wylogowuj się ani nie usuwaj aplikacji, dopóki projekt jest chroniony. Kopia na tym urządzeniu zostałaby utracona.

## Na jednym urządzeniu brakuje zadania

- Zsynchronizuj oba urządzenia, najpierw to, na którym wprowadzono zmianę.
- Sprawdź, czy oba używają tego samego konta i mają otwarty ten sam obszar roboczy.
- Zajrzyj na listy **Ukończone** i **Kosz**.

## Zmiany docierają z opóźnieniem

Gdy Dayline jest otwarty, pole **Aktualizacje na żywo** powinno pokazywać **Połączono**. Jeśli tak nie jest, Dayline sprawdza zmiany co 30 sekund. Niektóre serwery proxy przed serwerem uniemożliwiają aktualizacje na żywo.

> [!IMPORTANT]
> Nie usuwaj aplikacji ani się nie wylogowuj, aby rozwiązać problem z synchronizacją, gdy zmiany czekają na wysłanie. Zostałyby utracone.
