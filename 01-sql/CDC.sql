--Архитектура: промежуточная таблица + идемпотентное применение

--Шаг 1. Приём событий в staging (промежуточную таблицу)
/*CDC пишет события в stg_cdc_orders — «сырую» таблицу без преобразований. Каждое событие имеет:
event_id — уникальный идентификатор события (из CDC).
business_key — ключ сущности (например, OrderID + LineNumber).
event_version — версия события (например, updated_at или lsn/sequence из CDC).
operation — I (insert), U (update), D (delete).
payload — данные строки.
Ключевое: staging — это append-only таблица. События не обновляются и не удаляются, а только добавляются. Это позволяет восстановить историю и повторить обработку.*/

--Шаг 2. Идемпотентное применение по ключу и версии

--Применение в целевую таблицу dwh_orders делается через MERGE (upsert) с проверкой версии:

MERGE dwh_orders WITH (HOLDLOCK) AS target -- используем хинт WITH (HOLDLOCK) т.к. MERGE не атомарен. Аналог SERIALIZABLE
USING (
    SELECT
        business_key,
        event_version,
        operation,
        payload
    FROM stg_cdc_orders
    WHERE event_id IN (
        -- только события, которые ещё не применены
        SELECT event_id FROM stg_cdc_orders
        EXCEPT
        SELECT event_id FROM applied_cdc_events
    )
) AS source
ON target.business_key = source.business_key
WHEN MATCHED AND source.event_version > target.event_version THEN
    -- обновляем, только если версия новее
    UPDATE SET
        payload = source.payload,
        event_version = source.event_version,
        updated_at = CURRENT_TIMESTAMP
WHEN NOT MATCHED AND source.operation <> 'D' THEN
    -- вставляем новую строку (кроме delete)
    INSERT (business_key, payload, event_version, updated_at)
    VALUES (source.business_key, source.payload, source.event_version, CURRENT_TIMESTAMP)
WHEN MATCHED AND source.operation = 'D' THEN
    -- удаляем, если пришло событие delete
    DELETE;

/*Почему это идемпотентно:
Если событие пришло повторно, event_id уже есть в applied_cdc_events — оно не попадёт в source. Результат не изменится.
Если событие с более старой версией пришло позже, условие source.event_version > target.event_version не сработает — строка не обновится. 
Результат останется корректным (актуальная версия уже применена).
Если событие D (delete) пришло повторно, MERGE не найдёт строку для удаления (она уже удалена) — ошибки не будет.*/

--Шаг 3. Фиксация применённых событий

/*После успешного MERGE записываем event_id в applied_cdc_events (журнал применённых событий). 
Это гарантирует, что при повторном запуске мы не применим событие дважды.*/

INSERT INTO applied_cdc_events (event_id, applied_at)
SELECT event_id, CURRENT_TIMESTAMP
FROM stg_cdc_orders
WHERE event_id NOT IN (SELECT event_id FROM applied_cdc_events);


--Шаг 4. Продвижение контрольной позиции CDC (offset)

--Только после успешной фиксации данных (MERGE + запись в applied_cdc_events) можно продвигать offset CDC:

-- Псевдокод: фиксируем offset только после commit данных
COMMIT;  -- данные и applied_cdc_events зафиксированы
cdc_consumer.commit_offset(last_processed_offset);

/*Правило: offset продвигается после надёжной фиксации данных. Если упасть между COMMIT данных и commit_offset, при перезапуске CDC отдаст те же события снова, но applied_cdc_events уже их содержит — повторная обработка не изменит результат (идемпотентность). Если упасть до COMMIT данных, offset не продвинут, события будут обработаны заново — и это корректно, потому что данных ещё нет.

Сценарий падения на второй половине партии
Проверим, что повторение даёт тот же результат без дублей и потерь.
Исходная партия: 100 событий (event_1 ... event_100). Обработка падает после применения event_50 (данные закоммичены, offset не продвинут).
Что происходит при перезапуске:
CDC отдаёт события с последнего зафиксированного offset — то есть все 100 событий снова (потому что offset не продвинулся).
MERGE для event_1 ... event_50: они уже в applied_cdc_events, поэтому не попадают в source. Данные не меняются.
MERGE для event_51 ... event_100: их нет в applied_cdc_events, они применяются. Данные дополняются.
После MERGE все 100 event_id записываются в applied_cdc_events.
Offset продвигается.
Результат: данные содержат ровно 100 событий, без дублей (event_1 ... event_50 не применились дважды) и без потерь (event_51 ... event_100 применились). 
Повторный запуск даёт тот же результат.