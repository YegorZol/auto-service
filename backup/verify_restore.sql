-- Сверка исходной и восстановленной БД после этапа тестирования.
-- Выполнить под postgres в каждой базе. Только чтение.
-- Ожидаемые числа соответствуют текущему учебному набору (до приложения).
WITH checks(check_name, actual, expected) AS (
    VALUES
        ('Строки: appointment', (SELECT count(*) FROM public.appointment)::numeric, 30001::numeric),
        ('Строки: client', (SELECT count(*) FROM public.client)::numeric, 10003::numeric),
        ('Строки: employee', (SELECT count(*) FROM public.employee)::numeric, 53::numeric),
        ('Строки: employee_service', (SELECT count(*) FROM public.employee_service)::numeric, 303::numeric),
        ('Строки: order_status_history', (SELECT count(*) FROM public.order_status_history)::numeric, 100008::numeric),
        ('Строки: payment', (SELECT count(*) FROM public.payment)::numeric, 30003::numeric),
        ('Строки: repair_order', (SELECT count(*) FROM public.repair_order)::numeric, 25003::numeric),
        ('Строки: repair_order_part', (SELECT count(*) FROM public.repair_order_part)::numeric, 50002::numeric),
        ('Строки: repair_order_service', (SELECT count(*) FROM public.repair_order_service)::numeric, 75003::numeric),
        ('Строки: service', (SELECT count(*) FROM public.service)::numeric, 103::numeric),
        ('Строки: spare_part', (SELECT count(*) FROM public.spare_part)::numeric, 2003::numeric),
        ('Строки: vehicle', (SELECT count(*) FROM public.vehicle)::numeric, 15003::numeric),
        ('Представления public', (SELECT count(*) FROM information_schema.views WHERE table_schema='public')::numeric, 8::numeric),
        ('Триггеры проекта', (SELECT count(*) FROM pg_catalog.pg_trigger WHERE NOT tgisinternal AND tgrelid IN ('public.repair_order'::regclass, 'public.repair_order_part'::regclass) AND tgname IN ('trg_order_status_history','trg_validate_order_status','trg_update_spare_part_stock'))::numeric, 3::numeric),
        ('Индексы V004', (SELECT count(*) FROM pg_catalog.pg_indexes WHERE schemaname='public' AND indexname IN ('idx_repair_order_vehicle_created','idx_appointment_employee_start','idx_payment_order_status'))::numeric, 3::numeric),
        ('DEMO-001: стоимость', (SELECT total FROM public.v_order_payments WHERE order_number='DEMO-001'), 6300::numeric),
        ('DEMO-001: оплачено', (SELECT paid FROM public.v_order_payments WHERE order_number='DEMO-001'), 6300::numeric),
        ('DEMO-001: долг', (SELECT debt FROM public.v_order_payments WHERE order_number='DEMO-001'), 0::numeric),
        ('DEMO-002: долг', (SELECT debt FROM public.v_order_payments WHERE order_number='DEMO-002'), 3700::numeric),
        ('DEMO-003: долг к оплате', (SELECT collectible_debt FROM public.v_order_payments WHERE order_number='DEMO-003'), 0::numeric),
        ('Механик: право читать свои работы', has_table_privilege('auto_mechanic','auto_security.v_my_work','SELECT')::integer::numeric, 1::numeric),
        ('Механик: право читать зарплаты', has_column_privilege('auto_mechanic','public.employee','salary','SELECT')::integer::numeric, 0::numeric)
)
SELECT current_database() AS database_name,
       check_name, actual, expected,
       CASE WHEN actual IS NOT DISTINCT FROM expected THEN 'OK' ELSE 'FAIL' END AS result
FROM checks
ORDER BY check_name;
