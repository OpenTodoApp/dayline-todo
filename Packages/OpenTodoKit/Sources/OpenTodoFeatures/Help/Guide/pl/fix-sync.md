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

## Na jednym urządzeniu brakuje zadania

- Zsynchronizuj oba urządzenia, najpierw to, na którym wprowadzono zmianę.
- Sprawdź, czy oba używają tego samego konta i tego samego obszaru roboczego (**Obszar roboczy**).
- Zajrzyj na listy **Ukończone** i **Kosz**.

## Zmiany docierają z opóźnieniem

Gdy Dayline jest otwarty, pole **Aktualizacje na żywo** powinno pokazywać **Połączono**. Jeśli tak nie jest, Dayline sprawdza zmiany co 30 sekund. Niektóre serwery proxy przed serwerem uniemożliwiają aktualizacje na żywo.

> [!IMPORTANT]
> Nie usuwaj aplikacji ani się nie wylogowuj, aby rozwiązać problem z synchronizacją, gdy zmiany czekają na wysłanie. Zostałyby utracone.
