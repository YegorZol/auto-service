-- Подготовка двух экспериментов конкурентного доступа. Выполнить один раз
-- в auto_service под postgres после демонстрационных данных и V005.
BEGIN;
DO $$
DECLARE
    v_client bigint;
    v_vehicle bigint;
    v_reception bigint;
    v_mechanic bigint;
    v_service bigint;
    v_order bigint;
BEGIN
    IF EXISTS (SELECT 1 FROM public.repair_order WHERE order_number IN
        ('CONC-STOCK-A','CONC-STOCK-B','CONC-PAY'))
       OR EXISTS (SELECT 1 FROM public.spare_part WHERE sku='CONC-LAST-PART') THEN
        RAISE EXCEPTION 'Тестовый набор уже существует. Не запускайте подготовку повторно';
    END IF;
    SELECT client_id,vehicle_id,employee_id INTO STRICT v_client,v_vehicle,v_reception
    FROM public.repair_order WHERE order_number='DEMO-001';
    SELECT id INTO STRICT v_mechanic FROM public.employee WHERE email='mechanic@example.test';
    SELECT id INTO STRICT v_service FROM public.service WHERE name='Замена масла' AND base_price=1500;
    PERFORM public.current_employee_id();
    INSERT INTO public.spare_part(name,sku,manufacturer,category,unit_price,stock_quantity,min_stock,unit)
    VALUES ('Тестовая деталь конкурентного доступа','CONC-LAST-PART','Учебный поставщик','тест',100,1,0,'шт.');
    PERFORM public.create_repair_order('CONC-STOCK-A',v_client,v_vehicle,v_reception,55000,'Тест конкуренции: склад A');
    PERFORM public.create_repair_order('CONC-STOCK-B',v_client,v_vehicle,v_reception,55000,'Тест конкуренции: склад B');
    v_order := public.create_repair_order('CONC-PAY',v_client,v_vehicle,v_reception,55000,'Тест конкуренции: оплата');
    PERFORM public.add_service_to_order(v_order,v_service,v_mechanic);
    IF public.calculate_order_debt(v_order) IS DISTINCT FROM 1500::numeric THEN
        RAISE EXCEPTION 'Ожидался долг 1500 руб.';
    END IF;
    RAISE NOTICE 'Подготовлено: 3 тестовых заказа, остаток 1 шт., долг 1500 руб.';
END $$;
COMMIT;
