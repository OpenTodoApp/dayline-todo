<!-- keywords: nie synchronizuje, problem z synchronizacją, zawieszone, brakujące zadania, odrzucona zmiana, błąd, ponów, stare dane, nieudane -->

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
3. Jeśli nadal widać **Przejrzyj niezsynchronizowaną zmianę**, najpierw skopiuj pełny tekst z zadania. Podgląd może pokazać tylko jego początek.
4. W podglądzie wybierz **Anuluj**, aby zachować zmianę, lub **Odrzuć zmianę**, aby przywrócić ostatnią zsynchronizowaną wartość. Odrzucenia nie można cofnąć i nie usuwa ono wersji, która została już udostępniona.

Nie każdą zmianę można przejrzeć. Jeśli synchronizacja pozostaje wstrzymana, [uzyskaj pomoc](get-support.md), zanim się wylogujesz lub usuniesz aplikację.

Na tych kontach brakuje niektórych elementów sterujących lub są one wyłączone, bo szyfrowana synchronizacja jeszcze ich nie obsługuje. Używaj aplikacji internetowej OpenTodo, aby pisać komentarze, zmieniać przypomnienia, ustawiać powtarzanie oraz kończyć lub pomijać powtarzające się zadania. W Dayline nie można też zmienić opcji **Pokazuj zadania przypisane innym osobom** i **Ukończ podzadania z zadaniem nadrzędnym** ani ręcznej kolejności na listach **Dzisiaj** i **Nadchodzące**.

## Na jednym urządzeniu brakuje zadania

- Zsynchronizuj oba urządzenia, najpierw to, na którym wprowadzono zmianę.
- Sprawdź, czy oba używają tego samego konta i tego samego obszaru roboczego (**Obszar roboczy**).
- Zajrzyj na listy **Ukończone** i **Kosz**.

## Zmiany docierają z opóźnieniem

Gdy Dayline jest otwarty, pole **Aktualizacje na żywo** powinno pokazywać **Połączono**. Jeśli tak nie jest, Dayline sprawdza zmiany co 30 sekund. Niektóre serwery proxy przed serwerem uniemożliwiają aktualizacje na żywo.

> [!IMPORTANT]
> Nie usuwaj aplikacji ani się nie wylogowuj, aby rozwiązać problem z synchronizacją, gdy zmiany czekają na wysłanie. Zostałyby utracone.
