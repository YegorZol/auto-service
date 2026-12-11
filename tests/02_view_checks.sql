-- Проверка V003. Только чтение, данные не изменяются.
-- Запускается после демонстрационных данных и V003.
DO $$
BEGIN
    IF (SELECT count(*) FROM information_schema.views
        WHERE table_schema = 'public' AND table_name IN (
            'v_client_vehicles', 'v_appointment_schedule', 'v_active_repair_orders',
            'v_order_total', 'v_order_payments', 'v_low_stock_parts',
            'v_vehicle_service_history', 'v_employee_workload')) <> 8 THEN
        RAISE EXCEPTION 'Не все 8 представлений существуют';
    END IF;
    RAISE NOTICE 'Тест 1 OK: 8 представлений созданы';

    IF (SELECT count(*) FROM public.v_order_total) <> (SELECT count(*) FROM public.repair_order)
       OR (SELECT count(*) FROM public.v_order_payments) <> (SELECT count(*) FROM public.repair_order)
       OR EXISTS (SELECT repair_order_id FROM public.v_order_payments
                  GROUP BY repair_order_id HAVING count(*) <> 1) THEN
        RAISE EXCEPTION 'Неверная кардинальность финансовых представлений';
    END IF;
    RAISE NOTICE 'Тест 2 OK: одна строка на заказ в финансовых представлениях';

    IF (SELECT count(*) FROM public.v_order_payments WHERE order_number IN ('DEMO-001','DEMO-002','DEMO-003')) <> 3
       OR EXISTS (
           SELECT 1 FROM public.v_order_payments v
           JOIN (VALUES ('DEMO-001', 6300, 6300, 0, 0),
                        ('DEMO-002', 5700, 2000, 3700, 3700),
                        ('DEMO-003', 1200, 0, 1200, 0))
                AS expected(order_number, total, paid, debt, collectible_debt)
             ON v.order_number = expected.order_number
           WHERE (v.total, v.paid, v.debt, v.collectible_debt)
                 IS DISTINCT FROM (expected.total::numeric, expected.paid::numeric,
                                   expected.debt::numeric, expected.collectible_debt::numeric)
       ) THEN
        RAISE EXCEPTION 'Суммы демонстрационных заказов не совпадают';
    END IF;
    RAISE NOTICE 'Тест 3 OK: стоимость, оплата и задолженность демонстрационных заказов';

    -- Сравнение выборки массовых заказов с ранее протестированными функциями.
    IF EXISTS (
        SELECT 1 FROM public.v_order_payments v
        JOIN (SELECT id FROM public.repair_order ORDER BY id LIMIT 100) o
          ON o.id = v.repair_order_id
        WHERE v.total IS DISTINCT FROM public.calculate_order_total(o.id)
           OR v.paid IS DISTINCT FROM public.calculate_order_paid(o.id)
           OR v.debt IS DISTINCT FROM public.calculate_order_debt(o.id)
    ) THEN
        RAISE EXCEPTION 'Финансовые представления не совпадают с функциями';
    END IF;
    RAISE NOTICE 'Тест 4 OK: финансовые представления согласованы с функциями (100 заказов)';

    IF (SELECT count(*) FROM public.v_active_repair_orders) <>
           (SELECT count(*) FROM public.repair_order WHERE status NOT IN ('issued','cancelled'))
       OR (SELECT count(*) FROM public.v_vehicle_service_history) <>
           (SELECT count(*) FROM public.repair_order WHERE status IN ('completed','issued'))
       OR (SELECT count(*) FROM public.v_appointment_schedule) <>
           (SELECT count(*) FROM public.appointment)
       OR (SELECT count(*) FROM public.v_employee_workload) <>
           (SELECT count(*) FROM public.employee)
       OR (SELECT count(*) FROM public.v_low_stock_parts) <>
           (SELECT count(*) FROM public.spare_part WHERE stock_quantity <= min_stock)
       OR (SELECT count(*) FROM public.v_client_vehicles) <>
           (SELECT count(*) FROM public.client c LEFT JOIN public.vehicle v ON v.client_id = c.id) THEN
        RAISE EXCEPTION 'Неверное количество строк в одном из операционных представлений';
    END IF;
    RAISE NOTICE 'Тест 5 OK: операционные представления согласованы с таблицами';
END;
$$;
