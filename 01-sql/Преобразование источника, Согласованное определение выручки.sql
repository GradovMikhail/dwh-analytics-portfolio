-- Преобразование источника + согласованное определение выручки
-- Шаг 1. Дедупликация платежей по event_id с устойчивым порядком.

WITH payments_dedup AS (
    SELECT *
    FROM (
        SELECT *,
            ROW_NUMBER() OVER (
                PARTITION BY payment_id
                ORDER BY event_id DESC, paid_at DESC
            ) AS rn
        FROM payments
    ) t
    WHERE rn = 1
),
-- Шаг 2. Агрегация платежей до уровня заказа (без JOIN с позициями).

payments_agg AS (
    SELECT
        order_id,
        SUM(amount) AS paid_amount
    FROM payments_dedup
    GROUP BY order_id
),
-- Шаг 3. Агрегация возвратов до уровня заказа.

returns_agg AS (
    SELECT
        order_id,
        SUM(amount) AS returned_amount
    FROM returns
    GROUP BY order_id
),

-- Шаг 4. Соединение на уровне заказа + согласованное определение выручки.

revenue AS (
    SELECT
        o.order_id,
        o.amount AS order_amount,
        COALESCE(p.paid_amount, 0) AS paid_amount,
        COALESCE(r.returned_amount, 0) AS returned_amount,
        -- Выручка = оплаченная часть минус возвраты (net, cash-based)
        COALESCE(p.paid_amount, 0) - COALESCE(r.returned_amount, 0) AS revenue_net
    FROM orders o
    LEFT JOIN payments_agg p ON o.order_id = p.order_id
    LEFT JOIN returns_agg r ON o.order_id = r.order_id
    WHERE o.status = 'Shipped'  -- согласованный статус
)
SELECT
    SUM(order_amount) AS total_orders_gross,
    SUM(paid_amount) AS total_paid,
    SUM(returned_amount) AS total_returns,
    SUM(revenue_net) AS total_revenue_net
FROM revenue;
