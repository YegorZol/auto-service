-- 04_explain.sql — три эксперимента EXPLAIN (ANALYZE, BUFFERS).
-- Требуются V001–V003 и учебные данные (01_demo_data.sql, 02_generate_data.sql).
-- ВАЖНО: выполнить каждый запрос отдельно дважды: до V004 и после V004.
-- Перед первым экспериментом один раз выполнить ANALYZE; в отдельном окне Query Tool.
-- Не изменять данные и параметры между измерениями. Индексы PK/UNIQUE/EXCLUDE не удалять.
-- При сравнении учитывать узел чтения целевой таблицы, а не только поиск ID в подзапросе.
-- Значения ID выбираются по стабильным VIN, email и номеру заказа, а не по жёстко заданным ID.

-- 1. История заказов конкретного автомобиля за период.
-- Опорная дата берётся из синтетического заказа, чтобы запрос был воспроизводимым
-- независимо от дня генерации учебных данных.
EXPLAIN (ANALYZE, BUFFERS)
SELECT o.id, o.order_number, o.created_at, o.status, o.mileage
FROM public.repair_order o
WHERE o.vehicle_id = (
    SELECT v.id FROM public.vehicle v
    WHERE v.vin = 'XTS00000000000001'
)
AND o.created_at >= (
    SELECT r.created_at - interval '365 days'
    FROM public.repair_order r WHERE r.order_number = 'LOAD-15001'
)
ORDER BY o.created_at DESC;

-- 2. Расписание одного сотрудника на историческую дату (все статусы).
-- LOAD-10001 задаёт дату; сотрудник №41 обслуживает эту запись.
EXPLAIN (ANALYZE, BUFFERS)
SELECT a.id, a.vehicle_id, a.start_time, a.end_time, a.status
FROM public.appointment a
WHERE a.employee_id = (
    SELECT e.id FROM public.employee e
    WHERE e.email = 'load-employee-41@example.test'
)
AND a.start_time >= (
    SELECT date_trunc('day', r.created_at)
    FROM public.repair_order r WHERE r.order_number = 'LOAD-10001'
)
AND a.start_time < (
    SELECT date_trunc('day', r.created_at) + interval '1 day'
    FROM public.repair_order r WHERE r.order_number = 'LOAD-10001'
)
ORDER BY a.start_time;

-- 3. Успешные платежи по демонстрационному заказу.
EXPLAIN (ANALYZE, BUFFERS)
SELECT p.id, p.amount, p.method, p.paid_at
FROM public.payment p
WHERE p.repair_order_id = (
    SELECT r.id FROM public.repair_order r WHERE r.order_number = 'DEMO-001'
)
AND p.status = 'paid';
