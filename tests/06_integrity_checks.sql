-- Дополнительные тесты целостности после V005 и загрузки данных.
-- Запуск целиком под postgres, после 05_concurrency_cleanup.sql.
-- Все изменения строк откатываются; значения последовательностей могут увеличиться.
BEGIN;
SET LOCAL search_path = public, pg_catalog;
DO $$
DECLARE
    v_c1 bigint; v_c2 bigint; v_car1 bigint; v_test_client bigint; v_test_car bigint;
    v_admin bigint; v_reception bigint; v_mechanic bigint;
    v_s1 bigint; v_s2 bigint; v_filter bigint; v_oil bigint;
    v_order bigint; v_issued bigint; v_cancel bigint;
    v_appt bigint; v_adjacent bigint; v_start timestamptz;
    v_price numeric; v_stock numeric; v_total numeric; v_failed boolean;
BEGIN
    SELECT id, client_id INTO STRICT v_car1, v_c1 FROM public.vehicle WHERE vin='XTA00000000000001';
    SELECT id INTO STRICT v_c2 FROM public.client WHERE phone='+79000000002';
    SELECT id INTO STRICT v_admin FROM public.employee WHERE email='admin@example.test';
    SELECT id INTO STRICT v_reception FROM public.employee WHERE email='reception@example.test';
    SELECT id INTO STRICT v_mechanic FROM public.employee WHERE email='mechanic@example.test';
    SELECT id INTO STRICT v_s1 FROM public.service WHERE name='Замена масла';
    SELECT id INTO STRICT v_s2 FROM public.service WHERE name='Замена тормозных колодок';
    SELECT id INTO STRICT v_filter FROM public.spare_part WHERE sku='DEMO-FILTER';
    SELECT id INTO STRICT v_oil FROM public.spare_part WHERE sku='DEMO-OIL';
    SELECT id INTO STRICT v_issued FROM public.repair_order WHERE order_number='DEMO-001';

    -- 1. Корректная регистрация клиента и запрет дублирующего телефона.
    INSERT INTO public.client(full_name,phone,email)
    VALUES ('Тест целостности','+79999999998','integrity@example.test') RETURNING id INTO v_test_client;
    v_failed := false;
    BEGIN
        INSERT INTO public.client(full_name,phone) VALUES ('Дубликат','+79999999998');
    EXCEPTION WHEN unique_violation THEN v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 1: разрешён дубликат телефона'; END IF;
    RAISE NOTICE 'Тест 1 OK: регистрация клиента и уникальность телефона';

    -- 2. VIN: отклонение неверного и добавление корректного.
    v_failed := false;
    BEGIN
        INSERT INTO public.vehicle(client_id,brand,model,production_year,vin,license_plate,engine_type)
        VALUES (v_test_client,'Lada','Vesta',2020,'BADVIN','А987ВС116','бензин');
    EXCEPTION WHEN check_violation THEN v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 2: неверный VIN принят'; END IF;
    INSERT INTO public.vehicle(client_id,brand,model,production_year,vin,license_plate,engine_type)
    VALUES (v_test_client,'Lada','Vesta',2020,'XTT99999999999999','А987ВС116','бензин') RETURNING id INTO v_test_car;
    RAISE NOTICE 'Тест 2 OK: проверка VIN';

    -- Берём будущий свободный интервал после всех записей этого сотрудника.
    SELECT greatest(now(),coalesce(max(end_time),now()))+interval '1 day'
    INTO v_start FROM public.appointment WHERE employee_id=v_reception;

    -- 3. Нельзя записать чужой автомобиль.
    v_failed := false;
    BEGIN
        PERFORM public.create_appointment(v_c2,v_car1,v_reception,v_start,v_start+interval '30 min','Тест');
    EXCEPTION WHEN foreign_key_violation THEN v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 3: принят чужой автомобиль'; END IF;
    RAISE NOTICE 'Тест 3 OK: принадлежность автомобиля клиенту';

    -- 4. Пересечение запрещено, смежные интервалы разрешены.
    v_appt := public.create_appointment(v_test_client,v_test_car,v_reception,v_start,v_start+interval '30 min','Тест');
    v_failed := false;
    BEGIN
        PERFORM public.create_appointment(v_test_client,v_test_car,v_reception,v_start+interval '10 min',v_start+interval '40 min','Тест пересечения');
    EXCEPTION WHEN exclusion_violation THEN v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 4: пересечение разрешено'; END IF;
    v_adjacent := public.create_appointment(v_test_client,v_test_car,v_reception,v_start+interval '30 min',v_start+interval '60 min','Тест смежности');
    RAISE NOTICE 'Тест 4 OK: пересечение запрещено, смежные интервалы допустимы';

    -- 5. Отменённую запись нельзя перевести в completed.
    PERFORM public.set_appointment_status(v_adjacent,'cancelled');
    v_failed := false;
    BEGIN
        PERFORM public.set_appointment_status(v_adjacent,'completed');
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Недопустимый переход статуса записи%' THEN RAISE; END IF;
        v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 5: отменённая запись выполнена'; END IF;
    RAISE NOTICE 'Тест 5 OK: терминальный статус записи';

    v_order := public.create_repair_order('INTEGRITY-TEST',v_test_client,v_test_car,v_reception,10000,'Тест целостности');

    -- 6. Сотрудник без допуска не может выполнить услугу.
    IF EXISTS (SELECT 1 FROM public.employee_service WHERE employee_id=v_reception AND service_id=v_s1) THEN
        RAISE EXCEPTION 'Исходные данные изменены: приёмщик имеет тестируемый допуск';
    END IF;
    v_failed := false;
    BEGIN
        PERFORM public.add_service_to_order(v_order,v_s1,v_reception);
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%не имеет допуска%' THEN RAISE; END IF;
        v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 6: работа назначена без допуска'; END IF;
    RAISE NOTICE 'Тест 6 OK: проверка допуска';

    -- 7. Уволенный сотрудник с допуском не может получить новую работу.
    UPDATE public.employee SET status='dismissed' WHERE id=v_mechanic;
    v_failed := false;
    BEGIN
        PERFORM public.add_service_to_order(v_order,v_s1,v_mechanic);
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Сотрудник уволен%' THEN RAISE; END IF;
        v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 7: назначен уволенный сотрудник'; END IF;
    UPDATE public.employee SET status='active' WHERE id=v_mechanic;
    PERFORM public.add_service_to_order(v_order,v_s1,v_mechanic);
    RAISE NOTICE 'Тест 7 OK: назначение только действующего сотрудника';

    -- 8. Цена уже оформленного заказа не меняется вместе с прайс-листом.
    SELECT public.calculate_order_total(v_issued) INTO v_total;
    UPDATE public.service SET base_price=base_price+100 WHERE id=v_s1;
    UPDATE public.spare_part SET unit_price=unit_price+100 WHERE id=v_oil;
    IF public.calculate_order_total(v_issued) IS DISTINCT FROM v_total THEN
        RAISE EXCEPTION 'Тест 8: историческая стоимость изменилась';
    END IF;
    RAISE NOTICE 'Тест 8 OK: исторические цены сохранены';

    -- 9. Штучные детали нельзя добавлять дробным количеством.
    SELECT stock_quantity INTO v_stock FROM public.spare_part WHERE id=v_filter;
    v_failed := false;
    BEGIN
        PERFORM public.add_part_to_order(v_order,v_filter,0.5);
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%штучных товаров необходимо целое количество%' THEN RAISE; END IF;
        v_failed := true;
    END;
    IF NOT v_failed OR (SELECT stock_quantity FROM public.spare_part WHERE id=v_filter) IS DISTINCT FROM v_stock THEN
        RAISE EXCEPTION 'Тест 9: нарушена целостность штучного остатка';
    END IF;
    RAISE NOTICE 'Тест 9 OK: дробное количество штучных деталей запрещено';

    -- 10. Незавершённые работы не позволяют завершить заказ.
    PERFORM public.change_order_status(v_order,'in_progress');
    v_failed := false;
    BEGIN
        PERFORM public.change_order_status(v_order,'completed');
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%все работы должны быть выполнены%' THEN RAISE; END IF;
        v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 10: заказ завершён без выполнения работ'; END IF;
    PERFORM public.set_order_service_status(v_order,v_s1,'in_progress');
    PERFORM public.set_order_service_status(v_order,v_s1,'done');
    PERFORM public.change_order_status(v_order,'completed');
    RAISE NOTICE 'Тест 10 OK: завершение только после выполнения работ';

    -- 11. Выдача заказа с долгом запрещена.
    v_failed := false;
    BEGIN
        PERFORM public.change_order_status(v_order,'issued');
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Выдача разрешена только после полной оплаты%' THEN RAISE; END IF;
        v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 11: заказ выдан с долгом'; END IF;
    RAISE NOTICE 'Тест 11 OK: выдача только после полной оплаты';

    -- 12. Состав завершённого заказа неизменяем через управляемую операцию.
    v_failed := false;
    BEGIN
        PERFORM public.add_service_to_order(v_order,v_s2,v_mechanic);
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Состав заказа в статусе%изменять нельзя%' THEN RAISE; END IF;
        v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 12: состав завершённого заказа изменён'; END IF;
    RAISE NOTICE 'Тест 12 OK: состав завершённого заказа защищён';

    -- 13. Отмена нового заказа возвращает запчасть и записывает историю.
    v_cancel := public.create_repair_order('INTEGRITY-CANCEL',v_test_client,v_test_car,v_reception,10000,'Тест отмены');
    PERFORM public.add_part_to_order(v_cancel,v_filter,1);
    IF (SELECT stock_quantity FROM public.spare_part WHERE id=v_filter) IS DISTINCT FROM v_stock-1 THEN
        RAISE EXCEPTION 'Тест 13: остаток не уменьшился';
    END IF;
    PERFORM public.cancel_order(v_cancel);
    IF (SELECT stock_quantity FROM public.spare_part WHERE id=v_filter) IS DISTINCT FROM v_stock
       OR EXISTS (SELECT 1 FROM public.repair_order_part WHERE repair_order_id=v_cancel)
       OR NOT EXISTS (SELECT 1 FROM public.order_status_history WHERE repair_order_id=v_cancel AND old_status='created' AND new_status='cancelled') THEN
        RAISE EXCEPTION 'Тест 13: ошибка отмены';
    END IF;
    RAISE NOTICE 'Тест 13 OK: отмена возвращает запчасть, история записана';

    -- 14. Иерархия сотрудников не должна содержать циклов.
    PERFORM public.set_employee_manager(v_mechanic,v_admin);
    v_failed := false;
    BEGIN
        PERFORM public.set_employee_manager(v_admin,v_mechanic);
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Циклическое подчинение запрещено%' THEN RAISE; END IF;
        v_failed := true;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 14: разрешён цикл подчинения'; END IF;
    RAISE NOTICE 'Тест 14 OK: циклы подчинения запрещены';
    RAISE NOTICE 'ИТОГ: 14/14 дополнительных тестов пройдено';
END $$;
ROLLBACK;
