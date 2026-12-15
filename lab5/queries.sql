-- Финансы заказа
CREATE OR REPLACE VIEW order_finance AS
WITH androids AS (
    SELECT oa.order_id,
           SUM(a.call_price) AS call_price,
           SUM(a.operating_cost) AS operating_cost
    FROM order_android AS oa
    JOIN android AS a ON a.id = oa.android_id
    GROUP BY oa.order_id
),
purchases AS (
    SELECT op.order_id,
           SUM(op.quantity * sp.price) AS total,
           SUM(op.quantity * sp.price) FILTER (WHERE p.kind = 'alcohol') AS alcohol
    FROM order_product AS op
    JOIN orders AS o ON o.id = op.order_id
    JOIN shop_product AS sp ON sp.shop_id = o.shop_id AND sp.product_id = op.product_id
    JOIN product AS p ON p.id = op.product_id
    GROUP BY op.order_id
)
SELECT o.id AS order_id,
       o.client_id,
       o.started_at,
       COALESCE(pr.price, o.hours * an.call_price) + COALESCE(pu.total, 0) AS revenue,
       o.hours * an.operating_cost AS android_cost,
       COALESCE(pu.alcohol, 0) AS alcohol_cost
FROM orders AS o
         JOIN androids AS an ON an.order_id = o.id
         LEFT JOIN purchases AS pu ON pu.order_id = o.id
         LEFT JOIN promotion AS pr ON pr.id = o.promotion_id;


-- 1. Темы разговора по возрастным группам клиентов
WITH age_groups (age_group, min_age, max_age) AS (
    VALUES ('18-25', 18, 25),
           ('26-35', 26, 35),
           ('36-45', 36, 45),
           ('46-55', 46, 55),
           ('56 и старше', 56, 200)
),
     client_topic AS (
         SELECT c.id AS client_id,
                EXTRACT(YEAR FROM AGE(c.birth_date)) AS age,
                c.alco_experience,
                ot.topic_id,
                COUNT(*) AS orders_count,
                MAX(o.started_at) AS last_order
         FROM client AS c
                  JOIN orders AS o ON o.client_id = c.id
                  JOIN order_topic AS ot ON ot.order_id = o.id
         GROUP BY c.id, ot.topic_id
     ),
     months AS (
         SELECT COUNT(DISTINCT DATE_TRUNC('month', started_at)) AS n FROM orders
     )
SELECT g.age_group,
       t.name AS topic,
       ROUND(AVG(ct.alco_experience), 1) AS avg_alco_experience,
       COALESCE(SUM(ct.orders_count), 0) AS orders_total,
       ROUND(COALESCE(SUM(ct.orders_count), 0)::numeric / (SELECT n FROM months), 1) AS orders_per_month,
       MAX(ct.last_order)::date AS last_order_date
FROM age_groups AS g
         CROSS JOIN topic AS t
         LEFT JOIN client_topic AS ct
                   ON ct.topic_id = t.id
                       AND ct.age BETWEEN g.min_age AND g.max_age
GROUP BY g.age_group, g.min_age, t.name
ORDER BY g.min_age, orders_total DESC;


-- 2. Клиенты, для которых проводились спецмероприятия
WITH events AS (
    SELECT o.id AS order_id,
           o.client_id,
           o.started_at,
           DATE_TRUNC('month', o.started_at) AS month
FROM orders AS o
    JOIN promotion AS p ON p.id = o.promotion_id
WHERE p.price = 0
    ),
    event_androids AS (
SELECT order_id, COUNT(*) AS androids
FROM order_android
GROUP BY order_id
    ),
    client_month AS (
SELECT f.client_id,
    DATE_TRUNC('month', f.started_at) AS month,
    SUM(f.revenue) AS revenue,
    SUM(f.android_cost) AS android_cost
FROM order_finance AS f
GROUP BY f.client_id, DATE_TRUNC('month', f.started_at)
    )
SELECT c.full_name,
       c.alco_experience,
       c.address,
       e.started_at::date AS event_date,
    ea.androids,
       f.android_cost AS event_cost,
       cm.revenue AS month_revenue,
       cm.revenue - cm.android_cost AS month_profit
FROM events AS e
         JOIN client AS c ON c.id = e.client_id
         JOIN event_androids AS ea ON ea.order_id = e.order_id
         JOIN order_finance AS f ON f.order_id = e.order_id
         JOIN client_month AS cm ON cm.client_id = e.client_id AND cm.month = e.month
ORDER BY month_profit DESC;


-- 3. Подозрительные клиенты за прошлый месяц: любимая тема «Политика»
WITH report AS (
    SELECT DATE_TRUNC('month', CURRENT_DATE) - INTERVAL '1 month' AS month_start,
    DATE_TRUNC('month', CURRENT_DATE) AS month_end
    ),
    topic_rank AS (
SELECT o.client_id,
    ot.topic_id,
    ROW_NUMBER() OVER (PARTITION BY o.client_id
    ORDER BY COUNT(*) DESC, ot.topic_id) AS rn
FROM orders AS o
    JOIN order_topic AS ot ON ot.order_id = o.id
GROUP BY o.client_id, ot.topic_id
    )
SELECT c.full_name,
       EXTRACT(YEAR FROM AGE(c.birth_date)) AS age,
       c.address,
       SUM(f.revenue) AS revenue,
       COUNT(*) AS orders_count,
       ROUND(100 * SUM(f.alcohol_cost) / SUM(f.revenue), 1) AS alcohol_share_pct
FROM client AS c
         JOIN topic_rank AS tr ON tr.client_id = c.id AND tr.rn = 1
         JOIN topic AS t ON t.id = tr.topic_id
         JOIN order_finance AS f ON f.client_id = c.id
         CROSS JOIN report AS r
WHERE t.name = 'Политика'
  AND f.started_at >= r.month_start
  AND f.started_at < r.month_end
GROUP BY c.id
HAVING SUM(f.alcohol_cost) < 0.10 * SUM(f.revenue)
ORDER BY revenue DESC
    LIMIT 5;


-- 4. Андроиды, встречавшиеся с подозрительными клиентами за прошлый месяц
WITH report AS (
    SELECT DATE_TRUNC('month', CURRENT_DATE) - INTERVAL '1 month' AS month_start,
    DATE_TRUNC('month', CURRENT_DATE) AS month_end
    ),
    topic_rank AS (
SELECT o.client_id,
    ot.topic_id,
    ROW_NUMBER() OVER (PARTITION BY o.client_id
    ORDER BY COUNT(*) DESC, ot.topic_id) AS rn
FROM orders AS o
    JOIN order_topic AS ot ON ot.order_id = o.id
GROUP BY o.client_id, ot.topic_id
    ),
    suspicious AS (
SELECT f.client_id
FROM order_finance AS f
    JOIN topic_rank AS tr ON tr.client_id = f.client_id AND tr.rn = 1
    JOIN topic AS t ON t.id = tr.topic_id
    CROSS JOIN report AS r
WHERE t.name = 'Политика'
  AND f.started_at >= r.month_start
  AND f.started_at < r.month_end
GROUP BY f.client_id
HAVING SUM(f.alcohol_cost) < 0.10 * SUM(f.revenue)
    )
SELECT a.passport,
       a.class,
       STRING_AGG(DISTINCT o.android_name, ', ') AS names,
       COUNT(*) AS meetings,
       DENSE_RANK() OVER (ORDER BY COUNT(*) DESC) AS place
FROM suspicious AS s
    JOIN orders AS o ON o.client_id = s.client_id
    JOIN order_android AS oa ON oa.order_id = o.id
    JOIN android AS a ON a.id = oa.android_id
    CROSS JOIN report AS r
WHERE o.started_at >= r.month_start
  AND o.started_at < r.month_end
GROUP BY a.id
ORDER BY meetings DESC, a.passport;


-- 5. Заказы по трёхчасовым отрезкам суток
WITH slots AS (
    SELECT s AS slot,
           LPAD((s * 3)::text, 2, '0') || ':00 – ' || LPAD((s * 3 + 2)::text, 2, '0') || ':59' AS period
    FROM generate_series(0, 7) AS s
),
     slot_orders AS (
         SELECT FLOOR(EXTRACT(HOUR FROM f.started_at) / 3) AS slot,
                COUNT(*) AS orders_count,
                SUM(f.revenue) AS revenue
         FROM order_finance AS f
         GROUP BY 1
     ),
     days AS (
         SELECT MAX(started_at)::date - MIN(started_at)::date + 1 AS n FROM orders
     ),
     alcohol_rank AS (
         SELECT FLOOR(EXTRACT(HOUR FROM o.started_at) / 3) AS slot,
                al.type,
                RANK() OVER (PARTITION BY FLOOR(EXTRACT(HOUR FROM o.started_at) / 3)
                        ORDER BY SUM(op.quantity) DESC) AS rnk
         FROM orders AS o
                  JOIN order_product AS op ON op.order_id = o.id
                  JOIN alcohol AS al ON al.product_id = op.product_id
         GROUP BY 1, al.type
     )
SELECT s.period,
       COALESCE(so.orders_count, 0) AS orders_count,
       ROUND(100.0 * COALESCE(so.orders_count, 0)
                 / SUM(COALESCE(so.orders_count, 0)) OVER (
                   ORDER BY s.slot
                   ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING), 1) AS pct,
       ROUND(COALESCE(so.orders_count, 0)::numeric / (SELECT n FROM days), 2) AS per_day,
       COALESCE(so.revenue, 0) AS revenue,
       ROUND(so.revenue / so.orders_count, 2) AS avg_revenue,
       COALESCE(so.orders_count, 0)
           - LAG(COALESCE(so.orders_count, 0)) OVER (ORDER BY s.slot) AS change_vs_prev,
    (SELECT STRING_AGG(ar.type, ', ')
     FROM alcohol_rank AS ar
     WHERE ar.slot = s.slot AND ar.rnk = 1) AS top_alcohol
FROM slots AS s
         LEFT JOIN slot_orders AS so ON so.slot = s.slot
ORDER BY s.slot;

