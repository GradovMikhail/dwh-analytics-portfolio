--Шаг 1: Проверка SRM (Sample Ratio Mismatch)
/*Прежде чем смотреть на метрики, убедимся, что группы разделились корректно (например, 50/50). 
Если соотношение сильно отличается — результаты теста недействительны.*/
-- Проверка соотношения групп
SELECT
    variant,
    COUNT(DISTINCT user_id) AS users,
    CAST(COUNT(DISTINCT user_id) AS FLOAT) / SUM(COUNT(DISTINCT user_id)) OVER () AS actual_share
FROM experiment_assignments
WHERE experiment_name = 'checkout_redesign_v2'
  AND assignment_time >= '2026-11-01'
  AND assignment_time < '2026-11-15'
GROUP BY variant;
--Ожидание: actual_share близко к 0.5. Если нет — стоп, дальше считать нельзя.

--Шаг 2: Расчёт конверсии по группам
--Считаем уникальных пользователей и конверсии (доля пользователей, совершивших заказ).

WITH test_stats AS (
    SELECT
        a.variant,
        COUNT(DISTINCT a.user_id) AS users,
        COUNT(DISTINCT c.user_id) AS conversions,
        CAST(COUNT(DISTINCT c.user_id) AS FLOAT) / COUNT(DISTINCT a.user_id) AS conversion_rate
    FROM experiment_assignments a
    LEFT JOIN orders c
        ON c.user_id = a.user_id
        AND c.order_date >= a.assignment_time
        AND c.order_date < DATEADD(DAY, 7, a.assignment_time) -- окно 7 дней
    WHERE a.experiment_name = 'checkout_redesign_v2'
      AND a.assignment_time >= '2026-11-01'
      AND a.assignment_time < '2026-11-15'
    GROUP BY a.variant
)
SELECT * FROM test_stats;

--Шаг 3: Z-тест для двух пропорций (вручную)
--Считаем Z-статистику по формуле для пула пропорций. Используем SQRT и арифметику.

WITH test_stats AS (
    -- (результат Шага 2)
    SELECT variant, users, conversions, conversion_rate
    FROM (
        SELECT
            a.variant,
            COUNT(DISTINCT a.user_id) AS users,
            COUNT(DISTINCT c.user_id) AS conversions,
            CAST(COUNT(DISTINCT c.user_id) AS FLOAT) / COUNT(DISTINCT a.user_id) AS conversion_rate
        FROM experiment_assignments a
        LEFT JOIN orders c
            ON c.user_id = a.user_id
            AND c.order_date >= a.assignment_time
            AND c.order_date < DATEADD(DAY, 7, a.assignment_time)
        WHERE a.experiment_name = 'checkout_redesign_v2'
          AND a.assignment_time >= '2026-11-01'
          AND a.assignment_time < '2026-11-15'
        GROUP BY a.variant
    ) t
),
pivoted AS (
    SELECT
        MAX(CASE WHEN variant = 'control' THEN users END) AS n_control,
        MAX(CASE WHEN variant = 'control' THEN conversions END) AS x_control,
        MAX(CASE WHEN variant = 'treatment' THEN users END) AS n_treatment,
        MAX(CASE WHEN variant = 'treatment' THEN conversions END) AS x_treatment,
        MAX(CASE WHEN variant = 'control' THEN conversion_rate END) AS p_control,
        MAX(CASE WHEN variant = 'treatment' THEN conversion_rate END) AS p_treatment
    FROM test_stats
),
z_calc AS (
    SELECT
        *,
        CAST(x_control + x_treatment AS FLOAT) / (n_control + n_treatment) AS p_pooled
    FROM pivoted
)
SELECT
    p_control,
    p_treatment,
    p_treatment - p_control AS absolute_lift,
    (p_treatment - p_control) / p_control AS relative_lift,
    -- Z-статистика
    (p_treatment - p_control) /
        SQRT(
            p_pooled * (1 - p_pooled) * (1.0/n_control + 1.0/n_treatment)
        ) AS z_score,
    -- Приблизительный p-value через нормальное распределение (двусторонний)
    -- В MS SQL нет ERF, поэтому используем приближение или выносим в Python
    CASE
        WHEN ABS((p_treatment - p_control) /
            SQRT(p_pooled * (1 - p_pooled) * (1.0/n_control + 1.0/n_treatment))) > 1.96
        THEN 'Significant at 95%'
        ELSE 'Not significant'
    END AS conclusion
FROM z_calc;
--Интерпретация:
--|Z| > 1.96 → статистически значимо на уровне 95% (p < 0.05) .
--|Z| > 2.576 → значимо на уровне 99% (p < 0.01) .
--relative_lift — относительный прирост конверсии (то, что обычно показывает бизнес).
