-- 03_queries.sql — 15 аналитических и оперативных запросов автосервиса.
-- Раздел 3.2 курсовой. Выполнять после V001–V003 и загрузки учебных данных.
-- Все запросы только читают данные. Для просмотра результатов в pgAdmin
-- выделяйте один запрос целиком и выполняйте F5. Значения поиска — примеры.
-- Для календарных отчётов используется часовой пояс автосервиса (Казань).

-- 01. Клиенты и их автомобили: JOIN, одна строка на автомобиль.
-- LIMIT ограничивает только вывод для демонстрации, а не количество данных в БД.
SELECT c.id AS client_id, c.full_name, c.phone,
       v.id AS vehicle_id, v.brand, v.model, v.vin, v.license_plate
FROM public.client c
JOIN public.vehicle v ON v.client_id = c.id
ORDER BY c.id, v.id
LIMIT 20;

-- 02. Расписание на выбранную дату. Пример: завтра по местному времени сервиса.
-- Для произвольной даты замените выражение в CTE на DATE '2026-12-12'.
WITH params AS (
    SELECT (CURRENT_TIMESTAMP AT TIME ZONE 'Europe/Moscow')::date + 1 AS day
)
SELECT a.appointment_id, a.start_time AT TIME ZONE 'Europe/Moscow' AS local_start,
       a.end_time AT TIME ZONE 'Europe/Moscow' AS local_end,
       a.client_name, a.brand, a.model, a.employee_name, a.reason, a.status
FROM public.v_appointment_schedule a CROSS JOIN params p
WHERE a.start_time >= (p.day::timestamp AT TIME ZONE 'Europe/Moscow')
  AND a.start_time < ((p.day + 1)::timestamp AT TIME ZONE 'Europe/Moscow')
  AND a.status IN ('pending', 'confirmed')
ORDER BY a.start_time, a.appointment_id;

-- 03. Поиск клиента по уникальному номеру телефона.
SELECT id, full_name, phone, email, registration_date
FROM public.client
WHERE phone = '+79000000001';

-- 04. Поиск автомобиля по VIN с данными его владельца.
SELECT v.id AS vehicle_id, v.vin, v.brand, v.model, v.production_year,
       v.license_plate, c.full_name AS client_name, c.phone
FROM public.vehicle v
JOIN public.client c ON c.id = v.client_id
WHERE v.vin = 'XTA00000000000001';

-- 05. История завершённого обслуживания автомобиля по VIN.
SELECT order_number, actual_end, mileage, service_names, total, status
FROM public.v_vehicle_service_history
WHERE vin = 'XTA00000000000001'
ORDER BY actual_end DESC, repair_order_id DESC;

-- 06. Состав конкретного заказа: работы и запчасти отдельными строками.
-- UNION ALL сохраняет все позиции, не перемножая работы и запчасти.
SELECT 'Услуга' AS item_type, s.name AS item_name,
       rs.quantity::numeric AS quantity, 'усл.' AS unit,
       rs.unit_price, rs.line_total
FROM public.repair_order o
JOIN public.repair_order_service rs ON rs.repair_order_id = o.id
JOIN public.service s ON s.id = rs.service_id
WHERE o.order_number = 'DEMO-001'
UNION ALL
SELECT 'Запчасть', p.name, rp.quantity, p.unit, rp.unit_price, rp.line_total
FROM public.repair_order o
JOIN public.repair_order_part rp ON rp.repair_order_id = o.id
JOIN public.spare_part p ON p.id = rp.spare_part_id
WHERE o.order_number = 'DEMO-001'
ORDER BY item_type, item_name;

-- 07. Итоговая стоимость заказа (исторические цены позиций).
SELECT order_number, services_total, parts_total, total
FROM public.v_order_total
WHERE order_number = 'DEMO-001';

-- 08. Неоплаченные и частично оплаченные заказы с реальной задолженностью.
-- Отменённые заказы исключаются через collectible_debt.
SELECT order_number, status, total, paid, collectible_debt AS debt
FROM public.v_order_payments
WHERE collectible_debt > 0
ORDER BY collectible_debt DESC, order_number
LIMIT 20;

-- 09. Критические складские остатки: сколько нужно до минимального уровня.
SELECT sku, name, unit, stock_quantity, min_stock, shortage
FROM public.v_low_stock_parts
ORDER BY shortage DESC, sku
LIMIT 20;

-- 10. Выручка по месяцам (фактически принятые и не возвращённые платежи).
-- Это отчёт о поступлениях по статусу paid, а не бухгалтерский отчёт о прибыли.
SELECT date_trunc('month', paid_at AT TIME ZONE 'Europe/Moscow')::date AS month,
       COUNT(*) AS payment_count, SUM(amount) AS revenue
FROM public.payment
WHERE status = 'paid'
GROUP BY 1
ORDER BY 1;

-- 11. Популярные услуги: количество фактически выполненных единиц работы.
-- Отменённые заказы не учитываем; незавершённые работы не включаем.
SELECT s.id AS service_id, s.name, s.category,
       COUNT(DISTINCT rs.repair_order_id) AS order_count,
       SUM(rs.quantity) AS performed_quantity,
       SUM(rs.line_total) AS performed_work_value
FROM public.repair_order_service rs
JOIN public.repair_order o ON o.id = rs.repair_order_id
JOIN public.service s ON s.id = rs.service_id
WHERE rs.status = 'done' AND o.status <> 'cancelled'
GROUP BY s.id, s.name, s.category
ORDER BY performed_quantity DESC, s.id
LIMIT 10;

-- 12. Загрузка действующих сотрудников.
-- Оценка времени основана на нормативе услуг, а не фактическом табеле.
SELECT employee_name, position, appointment_count, upcoming_appointments,
       done_work_count, open_work_count, estimated_open_minutes
FROM public.v_employee_workload
WHERE status = 'active'
ORDER BY estimated_open_minutes DESC, upcoming_appointments DESC, employee_id;

-- 13. Средняя продолжительность завершённого ремонта по маркам автомобилей.
-- От оформления заказ-наряда до actual_end; не время работы отдельного механика.
SELECT v.brand, COUNT(*) AS completed_orders,
       ROUND(AVG(EXTRACT(EPOCH FROM (o.actual_end - o.created_at)) / 60), 2)
           AS avg_minutes
FROM public.repair_order o
JOIN public.vehicle v ON v.id = o.vehicle_id
WHERE o.status IN ('completed', 'issued') AND o.actual_end IS NOT NULL
GROUP BY v.brand
ORDER BY avg_minutes DESC, v.brand;

-- 14. Клиенты с наибольшей суммой успешных платежей.
SELECT c.id AS client_id, c.full_name,
       COUNT(DISTINCT o.id) AS paid_order_count, SUM(p.amount) AS total_paid
FROM public.client c
JOIN public.repair_order o ON o.client_id = c.id
JOIN public.payment p ON p.repair_order_id = o.id
WHERE p.status = 'paid'
GROUP BY c.id, c.full_name
ORDER BY total_paid DESC, c.id
LIMIT 10;

-- 15. Иерархия сотрудников: рекурсивный обход от руководителей верхнего уровня.
-- path задаёт порядок дерева и защищает обход от повторного посещения строки.
WITH RECURSIVE hierarchy AS (
    SELECT e.id, e.full_name, e.position, e.manager_id,
           0 AS depth, ARRAY[e.id] AS path
    FROM public.employee e
    WHERE e.manager_id IS NULL
    UNION ALL
    SELECT e.id, e.full_name, e.position, e.manager_id,
           h.depth + 1, h.path || e.id
    FROM public.employee e
    JOIN hierarchy h ON e.manager_id = h.id
    WHERE NOT (e.id = ANY(h.path))
)
SELECT id, manager_id, depth,
       repeat('    ', depth) || full_name AS employee_tree, position
FROM hierarchy
ORDER BY path;
