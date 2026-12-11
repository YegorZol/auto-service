-- V003__views.sql — восемь представлений для автосервиса.
-- После V001__schema.sql и V002__logic.sql. Данные не изменяются.
BEGIN;

-- 1. Клиенты и их автомобили. LEFT JOIN сохраняет клиентов без автомобилей.
CREATE OR REPLACE VIEW public.v_client_vehicles AS
SELECT c.id AS client_id, c.full_name AS client_name, c.phone, c.email,
       c.registration_date,
       v.id AS vehicle_id, v.brand, v.model, v.production_year,
       v.vin, v.license_plate, v.color, v.engine_type, v.engine_volume
FROM public.client c
LEFT JOIN public.vehicle v ON v.client_id = c.id;

-- 2. Расписание: все записи, включая завершённые и отменённые.
-- Период и статус выбираются внешним запросом.
CREATE OR REPLACE VIEW public.v_appointment_schedule AS
SELECT a.id AS appointment_id, a.start_time, a.end_time,
       a.status, a.reason, a.comment,
       c.id AS client_id, c.full_name AS client_name, c.phone AS client_phone,
       v.id AS vehicle_id, v.brand, v.model, v.license_plate,
       e.id AS employee_id, e.full_name AS employee_name
FROM public.appointment a
JOIN public.client c ON c.id = a.client_id
JOIN public.vehicle v ON v.id = a.vehicle_id
JOIN public.employee e ON e.id = a.employee_id;

-- 3. Активные заказы: в том числе завершённые, но ещё не выданные.
-- Отменённые и выданные заказы не входят в оперативный список.
CREATE OR REPLACE VIEW public.v_active_repair_orders AS
SELECT o.id AS repair_order_id, o.order_number, o.appointment_id,
       o.created_at, o.planned_end, o.actual_end, o.status,
       o.mileage, o.problem, o.result,
       c.id AS client_id, c.full_name AS client_name,
       v.id AS vehicle_id, v.brand, v.model, v.license_plate,
       e.id AS employee_id, e.full_name AS employee_name,
       (o.planned_end IS NOT NULL AND o.planned_end < CURRENT_TIMESTAMP
        AND o.status <> 'completed') AS is_overdue
FROM public.repair_order o
JOIN public.client c ON c.id = o.client_id
JOIN public.vehicle v ON v.id = o.vehicle_id
JOIN public.employee e ON e.id = o.employee_id
WHERE o.status IN ('created', 'diagnostics', 'in_progress', 'waiting_parts', 'completed');

-- 4. Стоимость заказов: работы и запчасти агрегируются независимо.
-- По одной строке на заказ, включая пустые и отменённые заказы.
CREATE OR REPLACE VIEW public.v_order_total AS
WITH service_totals AS (
    SELECT repair_order_id, SUM(line_total) AS services_total
    FROM public.repair_order_service
    GROUP BY repair_order_id
), part_totals AS (
    SELECT repair_order_id, SUM(line_total) AS parts_total
    FROM public.repair_order_part
    GROUP BY repair_order_id
)
SELECT o.id AS repair_order_id, o.order_number, o.status,
       COALESCE(s.services_total, 0) AS services_total,
       COALESCE(p.parts_total, 0) AS parts_total,
       COALESCE(s.services_total, 0) + COALESCE(p.parts_total, 0) AS total
FROM public.repair_order o
LEFT JOIN service_totals s ON s.repair_order_id = o.id
LEFT JOIN part_totals p ON p.repair_order_id = o.id;

-- 5. Оплата и задолженность. Только платежи со статусом paid.
-- debt совпадает с calculate_order_debt; collectible_debt исключает
-- отменённые заказы из реальной задолженности клиентов.
CREATE OR REPLACE VIEW public.v_order_payments AS
WITH paid_totals AS (
    SELECT repair_order_id, SUM(amount) AS paid,
           COUNT(*) AS paid_count
    FROM public.payment
    WHERE status = 'paid'
    GROUP BY repair_order_id
)
SELECT t.repair_order_id, t.order_number, t.status, t.total,
       COALESCE(p.paid, 0) AS paid,
       COALESCE(p.paid_count, 0) AS paid_count,
       t.total - COALESCE(p.paid, 0) AS debt,
       CASE WHEN t.status = 'cancelled' THEN 0::numeric
            ELSE t.total - COALESCE(p.paid, 0) END AS collectible_debt
FROM public.v_order_total t
LEFT JOIN paid_totals p ON p.repair_order_id = t.repair_order_id;

-- 6. Запчасти, запас которых достиг минимального уровня или ниже него.
CREATE OR REPLACE VIEW public.v_low_stock_parts AS
SELECT p.id AS spare_part_id, p.sku, p.name, p.manufacturer,
       p.category, p.unit, p.unit_price, p.stock_quantity, p.min_stock,
       p.min_stock - p.stock_quantity AS shortage
FROM public.spare_part p
WHERE p.stock_quantity <= p.min_stock;

-- 7. История фактически завершённого обслуживания автомобиля.
-- Одна строка на завершённый или выданный заказ, перечень услуг и стоимость.
CREATE OR REPLACE VIEW public.v_vehicle_service_history AS
WITH work_summary AS (
    SELECT rs.repair_order_id,
           COUNT(*) AS service_count,
           string_agg(s.name, ', ' ORDER BY s.name, s.id) AS service_names
    FROM public.repair_order_service rs
    JOIN public.service s ON s.id = rs.service_id
    GROUP BY rs.repair_order_id
)
SELECT v.id AS vehicle_id, v.vin, v.brand, v.model, v.license_plate,
       o.id AS repair_order_id, o.order_number, o.client_id,
       o.created_at, o.actual_end, o.status, o.mileage, o.problem, o.result,
       COALESCE(w.service_count, 0) AS service_count,
       w.service_names, t.services_total, t.parts_total, t.total
FROM public.vehicle v
JOIN public.repair_order o ON o.vehicle_id = v.id
JOIN public.v_order_total t ON t.repair_order_id = o.id
LEFT JOIN work_summary w ON w.repair_order_id = o.id
WHERE o.status IN ('completed', 'issued');

-- 8. Нагрузка сотрудников. Считаем записи и работы независимо.
-- Отменённые заказы исключаются, сотрудники без работ остаются в отчёте.
-- estimated_open_minutes — оценка по текущему нормативу услуги, не табель.
CREATE OR REPLACE VIEW public.v_employee_workload AS
WITH appointment_summary AS (
    SELECT employee_id,
           COUNT(*) FILTER (WHERE status <> 'cancelled') AS appointment_count,
           COUNT(*) FILTER (WHERE status IN ('pending', 'confirmed')
                             AND end_time > CURRENT_TIMESTAMP) AS upcoming_appointments
    FROM public.appointment
    GROUP BY employee_id
), work_summary AS (
    SELECT rs.employee_id,
           COUNT(*) AS work_count,
           COUNT(DISTINCT rs.repair_order_id) AS order_count,
           COUNT(*) FILTER (WHERE rs.status = 'done') AS done_work_count,
           COUNT(*) FILTER (WHERE rs.status IN ('pending', 'in_progress')
                             AND o.status IN ('created', 'diagnostics', 'in_progress', 'waiting_parts')) AS open_work_count,
           SUM(rs.quantity::bigint * s.duration_minutes) FILTER (
               WHERE rs.status IN ('pending', 'in_progress')
                 AND o.status IN ('created', 'diagnostics', 'in_progress', 'waiting_parts')
           ) AS estimated_open_minutes
    FROM public.repair_order_service rs
    JOIN public.repair_order o ON o.id = rs.repair_order_id
    JOIN public.service s ON s.id = rs.service_id
    WHERE o.status <> 'cancelled'
    GROUP BY rs.employee_id
)
SELECT e.id AS employee_id, e.full_name AS employee_name, e.position, e.status,
       COALESCE(a.appointment_count, 0) AS appointment_count,
       COALESCE(a.upcoming_appointments, 0) AS upcoming_appointments,
       COALESCE(w.work_count, 0) AS work_count,
       COALESCE(w.order_count, 0) AS order_count,
       COALESCE(w.done_work_count, 0) AS done_work_count,
       COALESCE(w.open_work_count, 0) AS open_work_count,
       COALESCE(w.estimated_open_minutes, 0) AS estimated_open_minutes
FROM public.employee e
LEFT JOIN appointment_summary a ON a.employee_id = e.id
LEFT JOIN work_summary w ON w.employee_id = e.id;

COMMIT;
