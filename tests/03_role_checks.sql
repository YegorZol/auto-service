-- Проверка V005 на демонстрационных данных. Запускать целиком от postgres
-- (суперпользователя). SET SESSION AUTHORIZATION меняет также session_user.
-- Все изменения, включая временную привязку групповых ролей, откатываются.
BEGIN;

-- Подготовка тестового контекста: эти привязки существуют только в транзакции.
INSERT INTO auto_security.employee_login(login_name,employee_id)
SELECT 'auto_receptionist',id FROM public.employee WHERE email='reception@example.test'
UNION ALL
SELECT 'auto_mechanic',id FROM public.employee WHERE email='mechanic@example.test';

CREATE TEMP TABLE role_test_ids ON COMMIT DROP AS
SELECT o.id AS order_id, rs.service_id, rs.employee_id, o.order_number
FROM public.repair_order o JOIN public.repair_order_service rs ON rs.repair_order_id=o.id
WHERE o.order_number='DEMO-002'
UNION ALL
SELECT o.id,rs.service_id,rs.employee_id,o.order_number
FROM public.repair_order o JOIN public.repair_order_service rs ON rs.repair_order_id=o.id
WHERE o.id=(SELECT min(o2.id) FROM public.repair_order o2
    JOIN public.repair_order_service rs2 ON rs2.repair_order_id=o2.id
    WHERE o2.order_number LIKE 'LOAD-%' AND o2.status='in_progress'
    AND rs2.employee_id<>(SELECT id FROM public.employee WHERE email='mechanic@example.test'));
GRANT SELECT ON role_test_ids TO auto_receptionist,auto_mechanic;

SET SESSION AUTHORIZATION auto_admin;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.employee WHERE salary>0) THEN
        RAISE EXCEPTION 'Администратор не видит сотрудников';
    END IF;
    BEGIN
        UPDATE public.order_status_history SET comment='test' WHERE false;
        RAISE EXCEPTION 'Администратору доступно прямое изменение истории';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    RAISE NOTICE 'Тест 1 OK: администратор читает зарплаты, история защищена';
END $$;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION auto_receptionist;
DO $$ DECLARE o bigint; p bigint; BEGIN
    SELECT order_id INTO STRICT o FROM pg_temp.role_test_ids WHERE order_number='DEMO-002';
    IF public.calculate_order_debt(o) IS DISTINCT FROM 3700::numeric THEN
        RAISE EXCEPTION 'Неверный долг'; END IF;
    p := public.register_payment(o,100,'cash');
    IF public.calculate_order_debt(o) IS DISTINCT FROM 3600::numeric THEN RAISE EXCEPTION 'Оплата не проведена'; END IF;
    PERFORM public.refund_payment(p);
    PERFORM public.change_order_status(o,'waiting_parts');
    PERFORM public.change_order_status(o,'in_progress');
    BEGIN
        UPDATE public.payment SET amount=1 WHERE false;
        RAISE EXCEPTION 'Приёмщик может напрямую менять платежи';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        UPDATE public.spare_part SET stock_quantity=0 WHERE false;
        RAISE EXCEPTION 'Приёмщик может напрямую менять остатки';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    RAISE NOTICE 'Тест 2 OK: приёмщик проводит платежи и статусы только через функции';
END $$;
RESET SESSION AUTHORIZATION;

DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.order_status_history h
        JOIN public.repair_order o ON o.id=h.repair_order_id
        JOIN public.employee e ON e.id=h.employee_id
        WHERE o.order_number='DEMO-002' AND h.new_status='waiting_parts'
          AND e.email='reception@example.test') THEN
        RAISE EXCEPTION 'Автор изменения не соответствует логину'; END IF;
    RAISE NOTICE 'Тест 3 OK: автор статуса определён по session_user';
END $$;

SET SESSION AUTHORIZATION auto_mechanic;
DO $$ DECLARE o bigint; s bigint; BEGIN
    IF NOT EXISTS (SELECT 1 FROM auto_security.v_my_work WHERE order_number='DEMO-002') OR
       EXISTS (SELECT 1 FROM auto_security.v_my_work WHERE employee_id<>public.current_employee_id()) THEN
        RAISE EXCEPTION 'Фильтр назначенных работ не работает'; END IF;
    SELECT order_id,service_id INTO STRICT o,s FROM pg_temp.role_test_ids WHERE order_number='DEMO-002';
    PERFORM auto_security.set_my_work_status(o,s,'done');
    IF NOT EXISTS (SELECT 1 FROM auto_security.v_my_work WHERE repair_order_id=o AND service_id=s AND work_status='done') THEN
        RAISE EXCEPTION 'Механик не смог завершить свою работу'; END IF;
    RAISE NOTICE 'Тест 4 OK: механик видит и меняет только свои работы';
    SELECT order_id,service_id INTO o,s FROM pg_temp.role_test_ids
        WHERE order_number LIKE 'LOAD-%' AND employee_id<>public.current_employee_id() LIMIT 1;
    IF NOT FOUND THEN RAISE EXCEPTION 'Не найден чужой активный заказ для теста'; END IF;
    BEGIN
        PERFORM auto_security.set_my_work_status(o,s,'done');
        RAISE EXCEPTION 'Механик может менять чужие работы';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM salary FROM public.employee LIMIT 1;
        RAISE EXCEPTION 'Механик видит зарплату';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM phone FROM public.client LIMIT 1;
        RAISE EXCEPTION 'Механик видит контакты клиентов';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        UPDATE public.order_status_history SET comment='test' WHERE false;
        RAISE EXCEPTION 'Механик может менять историю';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM public.register_payment(o,1,'cash');
        RAISE EXCEPTION 'Механик может принимать платежи';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    RAISE NOTICE 'Тест 5 OK: чужие работы, зарплаты, контакты, история и платежи защищены';
END $$;
RESET SESSION AUTHORIZATION;
ROLLBACK;
