--Агрегация заказов и ROW_NUMBER с устойчивым порядком для выбора заказа в актуальном состоянии и сохранения гранулярности при выборке.

WITH orders_current AS (
    SELECT *
    FROM (
        SELECT *,
            ROW_NUMBER() OVER (
                PARTITION BY order_id
                ORDER BY
                    cdc_sequence DESC,
                    updated_at DESC,
                    ingested_at DESC,
                    event_id DESC
            ) AS rn
        FROM orders_cdc
    ) t
    WHERE rn = 1
),
order_items_agg AS (
    SELECT
        order_id,
        SUM(price) AS items_total,
        COUNT(*) AS items_count
    FROM order_items
    GROUP BY order_id
)
SELECT
    o.order_id,
    o.amount AS order_amount,
    COALESCE(i.items_total, 0) AS items_total,
    COALESCE(i.items_count, 0) AS items_count
FROM orders_current o
LEFT JOIN order_items_agg i ON o.order_id = i.order_id;


/*orders_current дедуплицирует заказы по order_id с устойчивым порядком (CDC sequence + tie-breakers).

order_items_agg агрегирует позиции до уровня заказа в отдельном CTE — нет размножения.

LEFT JOIN соединяет уже агрегированные данные: одна строка заказа × одна строка агрегата = одна строка результата.

SUM(o.amount) и COUNT(*) по orders_current дают корректные суммы и количество заказов.*/