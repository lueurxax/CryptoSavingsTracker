# План сокращения кодовой базы CryptoSavingsTracker

**Цель** — уменьшить объём кода, который ИИ-агент читает для правильного изменения приложения. Сокращение исходников и расход контекста измеряются отдельно.

**Подход** — начать с одного повторяющегося правила, убрать подтверждённые лишние реализации и выделить один сервис по уже существующему интерфейсу. У каждого патча есть собственная проверка. Порядок дальнейшей работы определяют результаты пилота.

**Область** — Apple-приложение на SwiftUI и SwiftData, Android-приложение на Kotlin и Compose, их тесты и указатели на код. Основание — задача владельца репозитория и срез `e81214f3` от 28 ноября 2026 года. Для пошаговой реализации в Codex подходит `superpowers:executing-plans`.

## Исходный аудит на `e81214f3`

| Что посчитано | Файлы | Физические строки |
| --- | ---: | ---: |
| Swift в каталоге Apple-приложения, включая preview | 325 | 94 565 |
| Kotlin в Android `src/main` | 254 | 44 455 |
| **Исходники приложений** | **579** | **139 020** |
| Apple unit-, интеграционные и UI-тесты | 115 | 47 081 |
| Android unit- и инструментальные тесты | 113 | 29 435 |

В 19 файлах приложений размером от 1 000 строк находится 31 352 строки, около 23% исходников. Метрика учитывает физические строки, включая комментарии, пустые строки и последнюю строку без завершающего перевода. Область подсчёта на всех шагах задают шесть путей в команде ниже. Документация, ресурсы, отдельный Android-набор `debug` и результаты сборки лежат за пределами выборки.

Правило поиска валют находится в двух экранах общим объёмом **1 328 строк, или 59 052 байта**. Реализация записи транзакций занимает около **520 строк** внутри файла на **1 980 строк**, где также меняются цели, активы, планы и данные онбординга. Агент может читать фрагменты этих файлов. Экономию контекста покажут его фактические обращения к коду. [Форма актива](../../../ios/CryptoSavingsTracker/Views/AddAssetView.swift) · [Выбор валюты](../../../ios/CryptoSavingsTracker/Views/SearchableCurrencyPicker.swift) · [Сервисы записи](../../../ios/CryptoSavingsTracker/Services/PersistenceMutationServices.swift)

## Журнал количества строк

**База рефакторинга — `50444983`.** Между аудитом и фиксацией плана изменение Local Bridge добавило 16 строк Swift. Они уже включены в стартовый объём. По платформам это 94 581 строка приложения Apple и 44 455 строк Android. В тестах — 47 081 и 29 435 строк соответственно.

| Шаг | Срез Git | Приложения до → после (Δ) | Тесты до → после (Δ) | Всего после | Δ всего за шаг | Накопленная Δ плана |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Старт. Фиксация плана | `50444983` | 139 036 → 139 036 (0) | 76 516 → 76 516 (0) | 215 552 | 0 | 0 |

1. **Перед каждым шагом** записать исходный SHA и снять показания. **При закрытии каждого чекбокса** повторить замер и добавить строку в журнал. Для шагов реализации использовать номер этапа и пункта, например `1.2`. Для исследования или проверки указать название. Шаг без правок кода также получает строку с измеренной нулевой дельтой.
2. Дельта группы равна числу строк после шага минус число строк до него. Дельта всего шага — сумма дельт приложений и тестов. Для накопленного результата сложить дельты выполненных шагов. При росте коротко пояснить причину в графе «Шаг», например «добавлены регрессионные тесты». Перенос кода между файлами одной группы может дать ноль строк и выигрыш по контексту.
3. Если один коммит объединяет несколько шагов, снимать показания рабочей копии на границе каждого из них. В графе «Срез Git» указать исходный SHA и пометку «рабочая копия» либо пару SHA для завершённого патча. Сторонние изменения между шагами записывать отдельной строкой «Обновление базы». Они меняют абсолютный объём, их вклад в накопленный результат плана равен нулю.

Из корня репозитория `step_loc <SHA>` измеряет коммит, а `step_loc --untracked` измеряет рабочую копию с новыми файлами, учитывая правила `.gitignore`. Обе команды используют один набор путей.

```bash
step_loc() (
  set -o pipefail
  git grep --no-color --full-name -c -e '^' "$@" -- \
    ':(glob)ios/CryptoSavingsTracker/**/*.swift' \
    ':(glob)ios/CryptoSavingsTrackerTests/**/*.swift' \
    ':(glob)ios/CryptoSavingsTrackerUITests/**/*.swift' \
    ':(glob)android/app/src/main/**/*.kt' \
    ':(glob)android/app/src/test/**/*.kt' \
    ':(glob)android/app/src/androidTest/**/*.kt' |
    awk -F: '
      /(^|:)(ios\/CryptoSavingsTracker|android\/app\/src\/main)\// { app += $NF; next }
      { tests += $NF }
      END { if (NR) printf "app=%d tests=%d total=%d\n", app, tests, app + tests }'
)

step_loc 50444983
step_loc --untracked
```

## Как измерить расход контекста

- [ ] Зафиксировать базовый коммит и провести сравнение до и после на одной версии модели, с теми же инструментами, бюджетом и состоянием тестовых данных. Для каждого запуска открыть новый чат с чистой копией соответствующей версии. Передать агенту только задание из левой колонки. План и ответы для проверки хранить за пределами обеих экспериментальных копий.

| Задание для агента | Как проверить результат |
| --- | --- |
| На Apple при поиске криптовалют подними префикс имени выше префикса тикера. Сохрани приоритет точных совпадений. | На обоих экранах для запроса `bit` результаты идут в порядке «точный тикер, точное имя, префикс имени, префикс тикера, вхождение». Порядок при пустом запросе и выбор фиатной валюты проходят прежние проверки. Патч с таким изменением применяется только в одноразовой копии эксперимента. |
| Найди рабочий путь от вкладки месячного плана до изменения процента на iPhone и Mac. | Показаны реальные точки входа, применение значения на iPhone и фиксация изменения на Mac. [Корневой экран](../../../ios/CryptoSavingsTracker/Views/ContentView.swift) · [Контейнер](../../../ios/CryptoSavingsTracker/Views/Planning/MonthlyPlanningContainer.swift) · [Экран плана](../../../ios/CryptoSavingsTracker/Views/Planning/PlanningView.swift) |
| Найди обработку сбоя удаления взноса с автоматическим распределением. Покажи, как проверить повтор удаления. | Указаны операция удаления, восстановление строки при сбое и отдельная проверка пересчёта связанной истории. [Тесты атомарности](../../../ios/CryptoSavingsTrackerTests/PersistenceMutationAtomicityTests.swift) |
| Контрольная задача. Объясни округление подсказки взноса для достижения цели и поведение при недоступном курсе. | Сумма округляется вверх до точности валюты актива. При недоступном необходимом курсе подсказка скрыта. Расчёт и его отдельный файл тестов занимают 93 и 128 строк. [Расчёт](../../../ios/CryptoSavingsTracker/Services/TransactionGoalDepositSuggestion.swift) · [Тесты](../../../ios/CryptoSavingsTrackerTests/TransactionGoalDepositSuggestionTests.swift) |

- [ ] Для каждого задания записать правильность первого результата, объём текста из репозитория, фактически показанного модели, и время до проверенного ответа или патча. В объём включать автоматически загруженные инструкции, выдачу поиска, чтение кода, тестов и документации. Повторные чтения считать повторно. Считать токены одним токенизатором обеих версий. При отсутствии токенизатора использовать UTF-8 байты и указывать единицу. Из трассы модели, если доступна, взять также максимум входных токенов одного запроса и число уплотнений контекста.
- [ ] После этапа 1 сравнить задачу поиска валют и контроль. После этапов 1–3 подвести итоги для всех четырёх заданий. Сделать по три независимых запуска на задание и версию, чередуя версии. Для каждого задания взять медиану объёма до правильного результата и вычислить относительную экономию. **Предлагаемый порог для расширения — медианная экономия 30% по трём целевым заданиям** при сохранении числа правильных решений по каждому заданию и прохождении проверок поведения. Контрольный результат показать рядом. Ошибки и исчерпание бюджета входят в знаменатель доли успеха. При отсутствии правильного результата эффект по заданию не установлен. Если экономия ниже порога, следующий участок выбирать по фактическим чтениям агента.

## Этап 1. Одно правило поиска валют на Apple

Это первый патч пилота. Он затрагивает две действующие формы, имеет наблюдаемый результат и обходится без изменений хранения и сетевых запросов.

- [ ] Зафиксировать текущий порядок для точного тикера, точного имени, обоих видов префикса и произвольного вхождения. Включить смешанный регистр, два актива с одинаковым тикером и пустой запрос. У встроенного списка в `AddAssetView` пустой запрос сохраняет исходный порядок. `SearchableCurrencyPicker` сортирует по тикеру. Для фиатного поиска сохранить его локализованное сравнение.
- [ ] Создать `ios/CryptoSavingsTracker/Utilities/CurrencySearch.swift` с чистыми функциями `rankedMatches(in:query:)` для списка `[CoinInfo]` и `fiatCoins(from:)` для ISO-кодов. Перевести обе копии ранжирования криптовалют и оба построителя фиатного списка на эти функции. Порядком при пустом запросе и выделением текущей валюты управляют экраны, порциями по 100 результатов — `SearchableCurrencyPicker`. Добавить детерминированные примеры в `ios/CryptoSavingsTrackerTests/CurrencySearchTests.swift`.
- [ ] Проверить оба места вызова, тесты чистой функции и существующий UI-сценарий выбора EUR. Принять патч, когда правило ранжирования определяется в одном месте, обе формы сохраняют исходное поведение и чистый объём исходников уменьшается. [Тест выбора валюты](../../../ios/CryptoSavingsTrackerUITests/CryptoSavingsTrackerUITests.swift)

## Этап 2. Убрать ложные точки входа в месячное планирование

- [ ] Проследить маршрут `ContentView → MonthlyPlanningContainer → PlanningView` до компактного и широкого представлений. Проверить ссылки на все типы кандидатов в исходниках, preview, тестах, навигационных данных и скриптах. В исследованном срезе у `MonthlyPlanningView` и его `RequirementRow` вызовы замыкаются внутри старого файла. Удаление этого файла даёт **104 строки**. Сопроводить его правкой устаревших путей в действующих руководствах и проверить старт месяца, отмену старта и возврат в план того же месяца. [Старый экран](../../../ios/CryptoSavingsTracker/Views/MonthlyPlanningView.swift) · [Руководство по планированию](../../MONTHLY_PLANNING.md) · [Руководство по бюджету](../../BUDGET_CALCULATOR.md) · [UI-тесты цикла](../../../ios/CryptoSavingsTrackerUITests/MonthlyPlanningCycleUITests.swift)
- [ ] Отдельно проверить `FlexAdjustmentView.swift`, **490 строк**. У экрана не найден вызывающий код приложения, но он указан в матрице навигации и содержит единственные в Swift вызовы трекера с `NavigationJourney.goalContributionEditCancel`. Сначала проверить начало, отмену и завершение этого сценария на достижимом экране. Удалять старый экран и менять ссылку в матрице вместе, когда есть подтверждённый эквивалент. При расхождении оставить кандидата до решения по контракту телеметрии. [Старый экран настройки](../../../ios/CryptoSavingsTracker/Views/FlexAdjustmentView.swift) · [Матрица навигации](../../testing/navigation-parity-matrix.v1.json) · [Проверка маршрутов](../../../ios/CryptoSavingsTrackerTests/GoalDashboardNavigationContractTests.swift)
- [ ] В существующем `AGENTS.md` поправить корень Swift-исходников и расположение Xcode-проекта, указать Android `src/main`. В тематическом указателе достаточно пути «экран → владелец правила → ближайший тест». Для задачи на паритет месячного цикла дать ссылку на общие примеры входов и результатов обеих платформ. В эксперименте ETH Zürich дополнительные файлы инструкций увеличивали стоимость работы агентов, поэтому изменение указателей в этом репозитории оценивается тем же замером. [Инструкции репозитория](../../../AGENTS.md) · [Фикстуры месячного цикла](../../../shared-test-fixtures/monthly-cycle) · [Исследование ETH Zürich](https://www.sri.inf.ethz.ch/publications/gloaguen2026agentsmd)

## Этап 3. Сделать запись транзакций доступной отдельно от остальных операций SwiftData

- [ ] Перенести `TransactionMutationService` и два приватных типа `LinkedTransactionHistoryReplayUpdate` и `LinkedTransactionDeletionPlan` из `Services/PersistenceMutationServices.swift` в соседний `Services/TransactionMutationService.swift`. Сохранить `@MainActor`, `TransactionMutationServiceProtocol`, фабрику `DIContainer.makeTransactionMutationService(modelContext:)`, проверки доступа и границу одной операции записи. Проверить реальные вызовы из формы и истории транзакций. [Интерфейс](../../../ios/CryptoSavingsTracker/Services/Protocols/ServiceProtocols.swift) · [Фабрика](../../../ios/CryptoSavingsTracker/Utilities/DIContainer.swift)
- [ ] Проверить сохранение и удаление при ошибке, повтор в том же контексте, связанные распределения и историю. `MVPContainmentContractTests` и `OnboardingFlowContractTests` читают конкретные исходные файлы. Для перенесённых обязанностей направить проверку на новый файл или закрепить тот же инвариант поведенческим тестом. Для остальных обязанностей сохранить точность проверок. [Тесты атомарности](../../../ios/CryptoSavingsTrackerTests/PersistenceMutationAtomicityTests.swift) · [Контракты приложения](../../../ios/CryptoSavingsTrackerTests/MVPContainmentContractTests.swift) · [Контракты онбординга](../../../ios/CryptoSavingsTrackerTests/OnboardingFlowContractTests.swift)
- [ ] Следующим независимым патчем объединить две копии снимка состояния цели в `Services/GoalLifecycleMutationSnapshot.swift`. У `GoalLifecycleMutationSnapshot` и `GoalMutationLifecycleSnapshot` совпадают все шесть полей, `init(goal:)` и `restore(_:)`. Сохранить восстановление дат, статуса и напоминаний для обоих вызывающих сервисов. Проверить ошибку сохранения с незаписанными правками и ошибку отмены цели. Этот патч даёт чистое сокращение кода. [Операции жизненного цикла](../../../ios/CryptoSavingsTracker/Services/GoalLifecycleService.swift) · [Тесты сохранения цели](../../../ios/CryptoSavingsTrackerTests/GoalOnboardingMutationAtomicityTests.swift) · [Тесты отмены](../../../ios/CryptoSavingsTrackerTests/GoalLifecycleServiceTests.swift)

## Этап 4. Свести Android-исполнение месяца к рабочему маршруту

- [ ] Проверить путь `AppNavHost → Screen.Execution → ExecutionScreen`. Кнопки на экране планирования тоже используют `execution.ExecutionViewModel`. У пары `planning/MonthlyExecutionScreen.kt` и `planning/MonthlyExecutionViewModel.kt` обнаружены обращения из тестов, а также внутренние обращения пары. Вместе это **1 109 строк потенциального удаления до переноса проверок**. [Навигация](../../../android/app/src/main/java/com/xax/CryptoSavingsTracker/presentation/navigation/AppNavHost.kt) · [Контейнер планирования](../../../android/app/src/main/java/com/xax/CryptoSavingsTracker/presentation/planning/MonthlyPlanningContainer.kt)
- [ ] Сопоставить проверки с рабочими `ExecutionScreen` и `ExecutionViewModel`. Покрыть недоступный прогресс, блокировку завершения, доступную отмену, расчёт при разных валютах и восстановление после ошибки курса с сохранением посторонней ошибки действия. Для инструментального теста использовать также вход через навигацию. Переносить каждую существующую проверку с её исходным смыслом. [UI при недоступном прогрессе](../../../android/app/src/androidTest/java/com/xax/CryptoSavingsTracker/presentation/execution/ExecutionUnavailableContentTest.kt) · [Проверки валют](../../../android/app/src/test/java/com/xax/CryptoSavingsTracker/domain/usecase/execution/ExecutionCurrencyConversionTest.kt) · [Проверки восстановления курса](../../../android/app/src/test/java/com/xax/CryptoSavingsTracker/presentation/planning/MonthlyExecutionViewModelTest.kt) · [Проверки отмены](../../../android/app/src/test/java/com/xax/CryptoSavingsTracker/presentation/planning/MonthlyExecutionUnavailableTest.kt)
- [ ] Удалить дублирующую пару после подтверждения эквивалентности на рабочем маршруте. При различии в пользовательском поведении сохранить соответствующую реализацию до решения по этому различию. Сравнить расход контекста до и после на отдельном задании «Найди, где блокируется закрытие месяца при недоступном прогрессе и как пользователю отменить отслеживание». Принять результат по проходящим сценариям и чистому сокращению строк.

## Дальнейшие кандидаты

| Когда брать | Участок | Первый ограниченный шаг |
| --- | --- | --- |
| Если основное чтение приходится на тесты | Фикстуры импорта Apple | В `LocalBridgeImportApplyServiceTests` тело `makeEditedSnapshot` совпадает с существующим `makePhase2BridgeEditedSnapshot(from:)` в `TestHelpers.swift`. Заменить вызовы и убрать 58-строчное определение. Вариант в `BridgeImportValidationServiceTests` отличается тремя коллекциями истории и требует отдельного примера совместимости. [Общая фикстура](../../../ios/CryptoSavingsTrackerTests/TestHelpers.swift) · [Тест импорта](../../../ios/CryptoSavingsTrackerTests/LocalBridgeImportApplyServiceTests.swift) · [Тест валидации](../../../ios/CryptoSavingsTrackerTests/BridgeImportValidationServiceTests.swift) |
| Если задачи по Android-дашборду приводят агента в библиотеку графиков | Четыре Compose-файла в `presentation/charts`, 1 311 строк | Проверить внешние вызовы и действующий контракт дашборда. План Android перечисляет графики как возможности приложения. Закрыть вопрос об их использовании, затем удалять подтверждённые лишние компоненты вместе с устаревшими записями визуального эталона. [Графики](../../../android/app/src/main/java/com/xax/CryptoSavingsTracker/presentation/charts) · [План Android](../../ANDROID_DEVELOPMENT_PLAN.md) |
| Если чтение велико именно в задачах общего доступа или импорта | `FamilyShareServices.swift` — 3 687 строк, `OnChainTransactionImportService.swift` — 2 714, Android `OnChainTransactionRepositoryImpl.kt` — 2 442 | Для Family Sharing начать с уже обособленных `FamilyShareNamespaceActor` и `FamilyShareNamespaceExecutionHub`, сохранив тесты отзыва доступа при публикации. Для импорта выбрать один маршрут провайдера и его локальные фикстуры повторного импорта. Расширять перенос по результатам задачи на этот маршрут. [Family Sharing](../../../ios/CryptoSavingsTracker/Services/FamilySharing/FamilyShareServices.swift) · [Импорт Apple](../../../ios/CryptoSavingsTracker/Services/OnChainTransactionImportService.swift) · [Импорт Android](../../../android/app/src/main/java/com/xax/CryptoSavingsTracker/data/repository/OnChainTransactionRepositoryImpl.kt) |

## Проверки при реализации

Каждое изменение проходит свои тесты до и после. Для общей SwiftUI-части проверить сборку затронутых ветвей iOS, macOS и visionOS, для маршрутов — UI на соответствующей платформе. Модели SwiftData, схема Room, форматы обмена и правила округления задают границы совместимости. Например, каталог псевдонимов миграции Room v7 намеренно зафиксирован для старых баз и должен давать прежний результат при изменении рабочего каталога. [Контракт миграции](../../../android/app/src/main/java/com/xax/CryptoSavingsTracker/data/local/database/migration/AssetIdentityV7Normalizer.kt)

Команды запускаются из корня репозитория. Для UI-проверок Apple выбрать доступный iPhone через `xcrun simctl list devices available` и задать его UUID в `IOS_SIM_ID`. Инструментальным тестам Android нужен запущенный эмулятор.

```sh
xcodebuild -project ios/CryptoSavingsTracker.xcodeproj -scheme CryptoSavingsTrackerTests \
  -destination 'platform=macOS' test
xcodebuild -project ios/CryptoSavingsTracker.xcodeproj -scheme CryptoSavingsTrackerUITests \
  -destination "platform=iOS Simulator,id=$IOS_SIM_ID" test \
  -only-testing:CryptoSavingsTrackerUITests/CryptoSavingsTrackerUITests/testPublicGoalCurrencyPickerSelectsCatalogCell \
  -only-testing:CryptoSavingsTrackerUITests/MonthlyPlanningCycleUITests
python3 scripts/check_android_navigation_parity_matrix.py --report-out /tmp/crypto-context-navigation.json
(cd android && ./gradlew :app:testDebugUnitTest :app:connectedDebugAndroidTest)
```

Три кандидата на удаление целыми участками в этапах 2 и 4 дают 104, 490 и 1 109 строк, всего **1 703 строки до учёта замен**. Из них 1 599 зависят от проверки телеметрии и эквивалентности Android. Чистое сокращение и расход контекста на правильное решение фиксируются по мере завершения этапов.
