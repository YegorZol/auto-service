-- V005: разграничение доступа. Выполнять владельцем учебной БД с CREATEROLE
-- (в нашей установке — postgres). Групповые роли не имеют LOGIN.
BEGIN;
SET LOCAL search_path = pg_catalog, pg_temp;

DO $$
DECLARE r text;
BEGIN
    FOREACH r IN ARRAY ARRAY['auto_admin','auto_receptionist','auto_mechanic'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname=r) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS',r);
        ELSIF EXISTS (SELECT 1 FROM pg_roles WHERE rolname=r AND
                    (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls)) THEN
            RAISE EXCEPTION 'Роль % уже существует с неподходящими правами',r;
        END IF;
    END LOOP;
END $$;

-- Закрываем прямой доступ по умолчанию. Не трогаем функции btree_gist.
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON SCHEMA auto_security FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, auto_admin, auto_receptionist, auto_mechanic;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC, auto_admin, auto_receptionist, auto_mechanic;
REVOKE ALL ON TABLE auto_security.employee_login FROM PUBLIC, auto_admin, auto_receptionist, auto_mechanic;
REVOKE CREATE ON SCHEMA public FROM auto_admin, auto_receptionist, auto_mechanic;
REVOKE CREATE ON SCHEMA auto_security FROM auto_admin, auto_receptionist, auto_mechanic;
GRANT USAGE ON SCHEMA public TO auto_admin, auto_receptionist, auto_mechanic;
GRANT USAGE ON SCHEMA auto_security TO auto_mechanic;

-- Управляемые операции выполняются с правами владельца, а не вызывающей роли.
-- search_path фиксирован, все прикладные объекты в V002 квалифицированы схемой.
-- session_user в current_employee_id остаётся реальным логином подключения.
DO $$
DECLARE f record;
BEGIN
    FOR f IN SELECT p.oid::regprocedure AS signature, p.proname
      FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
      WHERE n.nspname='public' AND p.proname IN (
        'calculate_order_total','calculate_order_paid','calculate_order_debt',
        'create_appointment','register_payment','create_repair_order','lock_editable_order',
        'add_service_to_order','update_spare_part_stock','add_part_to_order',
        'set_order_part_quantity','remove_part_from_order','current_employee_id',
        'validate_order_status','record_order_status_history','change_order_status',
        'set_order_service_status','cancel_order','refund_payment',
        'set_order_service_quantity','remove_service_from_order','assign_order_service_employee',
        'set_appointment_status','set_employee_manager')
    LOOP
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, auto_admin, auto_receptionist, auto_mechanic', f.signature);
        EXECUTE format('ALTER FUNCTION %s SECURITY DEFINER', f.signature);
        EXECUTE format('ALTER FUNCTION %s SET search_path TO pg_catalog, pg_temp', f.signature);
        IF f.proname = 'set_employee_manager' THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO auto_admin', f.signature);
        ELSIF f.proname NOT IN ('lock_editable_order','update_spare_part_stock','validate_order_status','record_order_status_history') THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO auto_admin, auto_receptionist', f.signature);
        END IF;
    END LOOP;
END $$;

-- Администратор читает прикладные данные, управляет справочниками.
-- Заказы, оплаты, складские остатки и история не редактируются напрямую.
GRANT SELECT ON ALL TABLES IN SCHEMA public TO auto_admin;
GRANT INSERT (full_name,phone,email,hire_date,salary,position,status) ON public.employee TO auto_admin;
GRANT UPDATE (full_name,phone,email,hire_date,salary,position,status) ON public.employee TO auto_admin;
GRANT INSERT ON public.service, public.spare_part, public.employee_service TO auto_admin;
GRANT UPDATE (name,category,description,base_price,duration_minutes,status) ON public.service TO auto_admin;
GRANT UPDATE (name,sku,manufacturer,category,unit_price,min_stock) ON public.spare_part TO auto_admin;
GRANT UPDATE (qualification,admitted_on), DELETE ON public.employee_service TO auto_admin;

-- Приёмщик работает с клиентами, автомобилями, расписанием, заказами и оплатой.
-- Справочник сотрудников доступен без зарплаты и личных контактов.
GRANT SELECT ON public.client, public.vehicle, public.service, public.spare_part,
    public.appointment, public.repair_order, public.repair_order_service,
    public.repair_order_part, public.payment, public.order_status_history,
    public.employee_service TO auto_receptionist;
GRANT SELECT (id,full_name,position,status,manager_id) ON public.employee TO auto_receptionist;
GRANT SELECT ON public.v_client_vehicles, public.v_appointment_schedule,
    public.v_active_repair_orders, public.v_order_total, public.v_order_payments,
    public.v_low_stock_parts, public.v_vehicle_service_history, public.v_employee_workload TO auto_receptionist;
GRANT INSERT ON public.client, public.vehicle TO auto_admin, auto_receptionist;
GRANT UPDATE (full_name,phone,email,registration_date,address,notes) ON public.client TO auto_admin, auto_receptionist;
GRANT UPDATE (brand,model,production_year,vin,license_plate,color,engine_type,engine_volume) ON public.vehicle TO auto_admin, auto_receptionist;

-- Механик видит только назначенные ему работы, без ФИО и контактов клиента.
-- security_barrier защищает фильтр представления от пользовательских предикатов.
CREATE OR REPLACE VIEW auto_security.v_my_work WITH (security_barrier=true) AS
SELECT rs.repair_order_id, o.order_number, rs.service_id, s.name AS service_name,
       rs.employee_id, rs.quantity, rs.status AS work_status, o.status AS order_status,
       o.created_at, o.planned_end, v.brand, v.model, v.license_plate
FROM public.repair_order_service rs
JOIN public.repair_order o ON o.id=rs.repair_order_id
JOIN public.service s ON s.id=rs.service_id
JOIN public.vehicle v ON v.id=o.vehicle_id
WHERE rs.employee_id=public.current_employee_id() AND o.status <> 'cancelled';
REVOKE ALL ON auto_security.v_my_work FROM PUBLIC, auto_admin, auto_receptionist, auto_mechanic;
GRANT SELECT ON auto_security.v_my_work TO auto_mechanic;
GRANT EXECUTE ON FUNCTION public.current_employee_id() TO auto_mechanic;

-- Механик может менять только статус своей работы. Блокируем заказ до
-- проверки исполнителя: конкурентное переназначение не обойдёт проверку.
CREATE OR REPLACE FUNCTION auto_security.set_my_work_status(
    p_order_id bigint, p_service_id bigint, p_new_status text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, pg_temp AS $$
BEGIN
    PERFORM public.lock_editable_order(p_order_id);
    IF NOT EXISTS (SELECT 1 FROM public.repair_order_service
                   WHERE repair_order_id=p_order_id AND service_id=p_service_id
                     AND employee_id=public.current_employee_id()) THEN
        RAISE EXCEPTION 'Работа не назначена текущему сотруднику' USING ERRCODE='42501';
    END IF;
    PERFORM public.set_order_service_status(p_order_id,p_service_id,p_new_status);
END $$;
REVOKE ALL ON FUNCTION auto_security.set_my_work_status(bigint,bigint,text) FROM PUBLIC, auto_admin, auto_receptionist, auto_mechanic;
GRANT EXECUTE ON FUNCTION auto_security.set_my_work_status(bigint,bigint,text) TO auto_mechanic;

-- Пополнение склада — управляемая операция администратора.
CREATE OR REPLACE FUNCTION auto_security.restock_part(p_part_id bigint,p_quantity numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, pg_temp AS $$
BEGIN
    IF p_quantity IS NULL OR p_quantity <= 0 OR p_quantity IN ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)
       OR p_quantity <> round(p_quantity,3) THEN
        RAISE EXCEPTION 'Некорректное количество для пополнения склада';
    END IF;
    UPDATE public.spare_part SET stock_quantity=stock_quantity+p_quantity WHERE id=p_part_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Запчасть не найдена'; END IF;
END $$;
REVOKE ALL ON FUNCTION auto_security.restock_part(bigint,numeric) FROM PUBLIC, auto_admin, auto_receptionist, auto_mechanic;
GRANT USAGE ON SCHEMA auto_security TO auto_admin;
GRANT EXECUTE ON FUNCTION auto_security.restock_part(bigint,numeric) TO auto_admin;
COMMIT;
