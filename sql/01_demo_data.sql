-- Демонстрационные данные автосервиса. Запуск после V001 и V002.
-- Только для пустой учебной БД, от владельца базы. Запуск один раз.
BEGIN;
DO $$
DECLARE
    v_client1 BIGINT; v_client2 BIGINT; v_client3 BIGINT;
    v_car1 BIGINT; v_car2 BIGINT; v_car3 BIGINT;
    v_admin BIGINT; v_reception BIGINT; v_mechanic BIGINT;
    v_service1 BIGINT; v_service2 BIGINT; v_service3 BIGINT;
    v_part1 BIGINT; v_part2 BIGINT; v_part3 BIGINT;
    v_appointment BIGINT; v_order1 BIGINT; v_order2 BIGINT; v_order3 BIGINT;
BEGIN
    -- Защита от повторного запуска и смешивания с имеющимися данными.
    IF EXISTS (SELECT 1 FROM public.client) OR EXISTS (SELECT 1 FROM public.employee)
       OR EXISTS (SELECT 1 FROM public.service) OR EXISTS (SELECT 1 FROM public.spare_part) THEN
        RAISE EXCEPTION 'Демонстрационный набор предназначен для пустой базы';
    END IF;

    -- 1. Клиенты и их автомобили (вымышленные данные).
    INSERT INTO public.client(full_name, phone, email, address)
    VALUES ('Иванов Алексей Сергеевич', '+79000000001', 'ivanov@example.test', 'Казань') RETURNING id INTO v_client1;
    INSERT INTO public.client(full_name, phone, email, address)
    VALUES ('Петрова Анна Игоревна', '+79000000002', 'petrova@example.test', 'Казань') RETURNING id INTO v_client2;
    INSERT INTO public.client(full_name, phone, email, address)
    VALUES ('Сидоров Михаил Олегович', '+79000000003', 'sidorov@example.test', 'Казань') RETURNING id INTO v_client3;
    INSERT INTO public.vehicle(client_id,brand,model,production_year,vin,license_plate,color,engine_type,engine_volume)
    VALUES (v_client1,'Lada','Vesta',2020,'XTA00000000000001','А123ВС116','белый','бензин',1.60) RETURNING id INTO v_car1;
    INSERT INTO public.vehicle(client_id,brand,model,production_year,vin,license_plate,color,engine_type,engine_volume)
    VALUES (v_client2,'Kia','Rio',2019,'XWE00000000000002','В456ЕК116','серый','бензин',1.60) RETURNING id INTO v_car2;
    INSERT INTO public.vehicle(client_id,brand,model,production_year,vin,license_plate,color,engine_type,engine_volume)
    VALUES (v_client3,'Toyota','Camry',2021,'XW700000000000003','М789ОР116','чёрный','бензин',2.50) RETURNING id INTO v_car3;

    -- 2. Сотрудники и иерархия.
    INSERT INTO public.employee(full_name,position,phone,email,hire_date,salary)
    VALUES ('Волков Андрей Петрович','администратор','+79000000101','admin@example.test',CURRENT_DATE-365,90000) RETURNING id INTO v_admin;
    INSERT INTO public.employee(full_name,position,phone,email,hire_date,salary)
    VALUES ('Кузнецова Ольга Викторовна','мастер-приёмщик','+79000000102','reception@example.test',CURRENT_DATE-180,65000) RETURNING id INTO v_reception;
    INSERT INTO public.employee(full_name,position,phone,email,hire_date,salary)
    VALUES ('Смирнов Павел Денисович','механик','+79000000103','mechanic@example.test',CURRENT_DATE-180,75000) RETURNING id INTO v_mechanic;
    PERFORM public.set_employee_manager(v_reception,v_admin);
    PERFORM public.set_employee_manager(v_mechanic,v_admin);
    -- Привязка реальной учётной записи, под которой выполняется генератор.
    INSERT INTO auto_security.employee_login(login_name,employee_id) VALUES (session_user,v_admin);

    -- 3. Справочники и допуски.
    INSERT INTO public.service(name,category,description,base_price,duration_minutes)
    VALUES ('Замена масла','техническое обслуживание','Замена моторного масла',1500,45) RETURNING id INTO v_service1;
    INSERT INTO public.service(name,category,description,base_price,duration_minutes)
    VALUES ('Замена тормозных колодок','ремонт','Замена комплекта колодок',2500,60) RETURNING id INTO v_service2;
    INSERT INTO public.service(name,category,description,base_price,duration_minutes)
    VALUES ('Компьютерная диагностика','диагностика','Чтение кодов неисправностей',1200,30) RETURNING id INTO v_service3;
    INSERT INTO public.employee_service(employee_id,service_id,qualification)
    VALUES (v_mechanic,v_service1,'допущен'),(v_mechanic,v_service2,'допущен'),(v_mechanic,v_service3,'допущен');
    INSERT INTO public.spare_part(name,sku,manufacturer,category,unit_price,stock_quantity,min_stock,unit)
    VALUES ('Моторное масло 5W-30','DEMO-OIL','Учебный поставщик','масла',1200,100,10,'л') RETURNING id INTO v_part1;
    INSERT INTO public.spare_part(name,sku,manufacturer,category,unit_price,stock_quantity,min_stock,unit)
    VALUES ('Тормозные колодки','DEMO-PADS','Учебный поставщик','тормозная система',3200,10,3,'комплект') RETURNING id INTO v_part2;
    INSERT INTO public.spare_part(name,sku,manufacturer,category,unit_price,stock_quantity,min_stock,unit)
    VALUES ('Масляный фильтр','DEMO-FILTER','Учебный поставщик','фильтры',500,5,5,'шт.') RETURNING id INTO v_part3;

    -- 4. Будущая запись (без заказ-наряда); создаём через функцию.
    v_appointment := public.create_appointment(v_client3,v_car3,v_reception,
        now()+interval '1 day',now()+interval '1 day 30 minutes','Компьютерная диагностика');
    PERFORM public.set_appointment_status(v_appointment,'confirmed');

    -- 5. Заказ 1: завершён и выдан; 1500 + 4*1200 = 6300 руб.
    v_order1 := public.create_repair_order('DEMO-001',v_client1,v_car1,v_reception,55000,'Плановое ТО');
    PERFORM public.add_service_to_order(v_order1,v_service1,v_mechanic);
    PERFORM public.add_part_to_order(v_order1,v_part1,4);
    PERFORM public.change_order_status(v_order1,'in_progress');
    PERFORM public.set_order_service_status(v_order1,v_service1,'in_progress');
    PERFORM public.set_order_service_status(v_order1,v_service1,'done');
    PERFORM public.change_order_status(v_order1,'completed','Масло заменено');
    PERFORM public.register_payment(v_order1,5000,'card','DEMO-PAY-001');
    PERFORM public.register_payment(v_order1,1300,'cash','DEMO-PAY-002');
    PERFORM public.change_order_status(v_order1,'issued');

    -- 6. Заказ 2: в работе; частичная оплата, долг 3700 руб.
    v_order2 := public.create_repair_order('DEMO-002',v_client2,v_car2,v_reception,81000,'Износ колодок');
    PERFORM public.add_service_to_order(v_order2,v_service2,v_mechanic);
    PERFORM public.add_part_to_order(v_order2,v_part2,1);
    PERFORM public.change_order_status(v_order2,'in_progress');
    PERFORM public.set_order_service_status(v_order2,v_service2,'in_progress');
    PERFORM public.register_payment(v_order2,2000,'card','DEMO-PAY-003');

    -- 7. Заказ 3: отменён; возврат фильтра на склад через DELETE-триггер.
    v_order3 := public.create_repair_order('DEMO-003',v_client3,v_car3,v_reception,32000,'Проверка автомобиля');
    PERFORM public.add_service_to_order(v_order3,v_service3,v_mechanic);
    PERFORM public.add_part_to_order(v_order3,v_part3,1);
    PERFORM public.cancel_order(v_order3);

    -- 8. Самопроверка: исключение откатит весь набор данных.
    IF public.calculate_order_total(v_order1) IS DISTINCT FROM 6300::numeric
       OR public.calculate_order_debt(v_order1) IS DISTINCT FROM 0::numeric
       OR public.calculate_order_debt(v_order2) IS DISTINCT FROM 3700::numeric
       OR (SELECT stock_quantity FROM public.spare_part WHERE id=v_part1) IS DISTINCT FROM 96::numeric
       OR (SELECT stock_quantity FROM public.spare_part WHERE id=v_part2) IS DISTINCT FROM 9::numeric
       OR (SELECT stock_quantity FROM public.spare_part WHERE id=v_part3) IS DISTINCT FROM 5::numeric
       OR (SELECT count(*) FROM public.order_status_history WHERE repair_order_id IN (v_order1,v_order2,v_order3)) <> 8
    THEN RAISE EXCEPTION 'Контрольные значения демонстрационного набора не совпали'; END IF;
    RAISE NOTICE 'Демонстрационный набор создан; контрольные значения совпали';
END;
$$;
COMMIT;
