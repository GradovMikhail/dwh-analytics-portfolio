--Ранжирование клиентов по сумме заказов внутри каждого региона
SELECT
    customer_id,
    region,
    total_amount,
    RANK() OVER (PARTITION BY region ORDER BY total_amount DESC) AS rank_in_region
FROM customer_totals;

--Скользящий итог
SUM(amount) OVER (PARTITION BY customer_id ORDER BY order_date
                  ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running_total

--доля общего итога 
SUM(amount) OVER (PARTITION BY region) AS region_total,
amount / SUM(amount) OVER (PARTITION BY region) AS share_in_region

--сравнение продажи текущего месяца с предыдущим
SELECT
    month,
    sales,
    LAG(sales, 1) OVER (ORDER BY month) AS prev_month_sales,
    sales - LAG(sales, 1) OVER (ORDER BY month) AS diff
FROM monthly_sales;

-- top 3 клиента по сумме заказов в каждом регионе.
WITH ranked AS (
    SELECT
        customer_id,
        region,
        total_amount,
        ROW_NUMBER() OVER (PARTITION BY region ORDER BY total_amount DESC) AS rn
    FROM customer_totals
)
SELECT * FROM ranked WHERE rn <= 3;

--удаление дубликатов
WITH ranked AS (
    SELECT *,
           ROW_NUMBER() OVER (PARTITION BY email ORDER BY created_at DESC) AS rn
    FROM users
)
DELETE FROM ranked WHERE rn > 1;

--скользящие средние за 7 дней
SELECT
    date,
    sales,
    AVG(sales) OVER (ORDER BY date ROWS BETWEEN 6 PRECEDING AND CURRENT ROW) AS moving_avg_7d
FROM daily_sales;

--Разница с предыдущим значением (MoM growth)
SELECT
    month,
    revenue,
    revenue - LAG(revenue) OVER (ORDER BY month) AS mom_diff,
    (revenue - LAG(revenue) OVER (ORDER BY month)) / LAG(revenue) OVER (ORDER BY month) * 100 AS mom_pct
FROM monthly_revenue;

--Рекурсивный СТЕ. Для каждого сотрудника вывести его уровень в иерархии и полный путь от CEO
WITH RECURSIVE org AS (
    -- Якорь: CEO (у него нет руководителя)
    SELECT
        id,
        name,
        manager_id,
        0 AS level,
        CAST(name AS VARCHAR(1000)) AS path
    FROM employees
    WHERE manager_id IS NULL

    UNION ALL

    -- Рекурсивная часть: подчинённые текущего уровня
    SELECT
        e.id,
        e.name,
        e.manager_id,
        o.level + 1,
        CAST(o.path || ' → ' || e.name AS VARCHAR(1000))
    FROM employees e
    JOIN org o ON e.manager_id = o.id
)
SELECT * FROM org ORDER BY level, id;

/*Когортный анализ. 
  Группируем пользователей по «когорте» (обычно — месяц первой покупки/регистрации) и смотрим, как они ведут себя в последующие периоды. 
  Главный вопрос: «остаются ли пользователи, пришедшие в январе, активными в феврале, марте и т.д.?»
  Ключевая идея: когорта определяется один раз — по первому событию пользователя. 
  Затем для каждого пользователя считаем «возраст» (номер периода с момента первого события) и агрегируем метрику.*/

WITH first_purchase AS (
    SELECT
        user_id,
        MIN(DATE_TRUNC('month', order_date)) AS cohort_month
    FROM orders
    GROUP BY user_id
),
user_activity AS (
    SELECT DISTINCT
        o.user_id,
        fp.cohort_month,
        DATE_TRUNC('month', o.order_date) AS activity_month
    FROM orders o
    JOIN first_purchase fp ON o.user_id = fp.user_id
),
cohort_data AS (
    SELECT
        cohort_month,
        activity_month,
        -- «возраст» когорты в месяцах
        (EXTRACT(YEAR FROM activity_month) - EXTRACT(YEAR FROM cohort_month)) * 12
        + (EXTRACT(MONTH FROM activity_month) - EXTRACT(MONTH FROM cohort_month)) AS month_number,
        COUNT(DISTINCT user_id) AS users
    FROM user_activity
    GROUP BY cohort_month, activity_month
)
SELECT
    cohort_month,
    month_number,
    users,
    -- Retention: доля от размера когорты в месяц 0
    users * 1.0 / FIRST_VALUE(users) OVER (
        PARTITION BY cohort_month ORDER BY month_number
    ) AS retention_rate
FROM cohort_data
ORDER BY cohort_month, month_number;

/*RFM-анализ. сегментация клиентов по трём метрикам — Recency (давность последней покупки)
                                                    , Frequency (частота покупок)
													, Monetary (сумма покупок). 
  Каждая метрика разбивается на квантили (обычно 1–5), и клиент получает три оценки. 
  Комбинация оценок даёт сегмент («чемпионы», «спящие», «лояльные» и т.д.).*/

WITH customer_metrics AS (
    SELECT
        customer_id,
        MAX(order_date) AS last_order_date,
        COUNT(DISTINCT order_id) AS frequency,
        SUM(amount) AS monetary
    FROM orders
    GROUP BY customer_id
),
rfm_scores AS (
    SELECT
        customer_id,
        -- Recency: чем меньше дней, тем лучше (5 — недавно, 1 — давно)
        NTILE(5) OVER (ORDER BY last_order_date DESC) AS r_score,
        -- Frequency и Monetary: чем больше, тем лучше
        NTILE(5) OVER (ORDER BY frequency ASC) AS f_score,
        NTILE(5) OVER (ORDER BY monetary ASC) AS m_score
    FROM customer_metrics
)
SELECT
    customer_id,
    r_score,
    f_score,
    m_score,
    -- Сегментация по комбинации оценок
    CASE
        WHEN r_score >= 4 AND f_score >= 4 AND m_score >= 4 THEN 'Champions'
        WHEN r_score >= 3 AND f_score >= 3 THEN 'Loyal'
        WHEN r_score <= 2 AND f_score >= 3 THEN 'At Risk'
        WHEN r_score <= 2 AND f_score <= 2 THEN 'Lost'
        ELSE 'Others'
    END AS segment
FROM rfm_scores;

/* Gaps-and-Islands. 
   Суть: найти непрерывные последовательности (islands) в данных и промежутки (gaps) между ними. 
   Классика: «найти периоды, когда пользователь заходил каждый день подряд», «найти пропуски в нумерации заказов», «определить стаж непрерывной работы».
   Ключевая идея: если из «порядкового номера» вычесть ROW_NUMBER() внутри группы, то для непрерывной последовательности разность будет константой. Это и есть «остров».*/

WITH daily_activity AS (
    SELECT DISTINCT user_id, activity_date
    FROM events
),
grouped AS (
    SELECT
        user_id,
        activity_date,
        -- Разность: дата минус порядковый номер = константа для непрерывной серии
        activity_date - INTERVAL '1 day' * ROW_NUMBER() OVER (
            PARTITION BY user_id ORDER BY activity_date
        ) AS group_id
    FROM daily_activity
)
SELECT
    user_id,
    MIN(activity_date) AS island_start,
    MAX(activity_date) AS island_end,
    COUNT(*) AS days_in_island
FROM grouped
GROUP BY user_id, group_id
HAVING COUNT(*) >= 3  -- например, только серии от 3 дней
ORDER BY user_id, island_start;

-- Дедупликация.
WITH ranked AS (
    SELECT *,
        ROW_NUMBER() OVER (
            PARTITION BY business_key
            ORDER BY
                updated_at DESC,      -- бизнес-версия
                ingested_at DESC,     -- когда попало в DWH
                source_priority DESC, -- приоритет источника
                id DESC               -- детерминированный tie-breaker
        ) AS rn
    FROM source_table
    WHERE ingested_at >= CURRENT_DATE - INTERVAL '7 days'  -- только свежие партиции
)
SELECT * FROM ranked WHERE rn = 1;
