-- V002__logic.sql — функции, управляемые операции и триггеры.
-- После V001__schema.sql. Управляемые операции и финансовые расчёты.
BEGIN;

-- 1. Стоимость заказ-наряда: работы + запчасти.
-- Для существующего пустого заказа результат 0; для неизвестного id — NULL.
CREATE OR REPLACE FUNCTION public.calculate_order_total(p_order_id BIGINT)
RETURNS NUMERIC
LANGUAGE sql
STABLE
AS $$
    SELECT
        COALESCE((SELECT SUM(line_total)
                  FROM public.repair_order_service
                  WHERE repair_order_id = p_order_id), 0)
        +
        COALESCE((SELECT SUM(line_total)
                  FROM public.repair_order_part
                  WHERE repair_order_id = p_order_id), 0)
    FROM public.repair_order
    WHERE id = p_order_id;
$$;

-- 2. Сумма успешных платежей. Возвраты и отмены не учитываются.
CREATE OR REPLACE FUNCTION public.calculate_order_paid(p_order_id BIGINT)
RETURNS NUMERIC
LANGUAGE sql
STABLE
AS $$
    SELECT COALESCE((SELECT SUM(amount)
                     FROM public.payment
                     WHERE repair_order_id = p_order_id AND status = 'paid'), 0)
    FROM public.repair_order
    WHERE id = p_order_id;
$$;

-- 3. Задолженность = стоимость - оплата.
CREATE OR REPLACE FUNCTION public.calculate_order_debt(p_order_id BIGINT)
RETURNS NUMERIC
LANGUAGE sql
STABLE
AS $$
    SELECT public.calculate_order_total(p_order_id)
         - public.calculate_order_paid(p_order_id);
$$;

-- 4. Создание записи на обслуживание. Возвращает id новой записи.
CREATE OR REPLACE FUNCTION public.create_appointment(
    p_client_id BIGINT,
    p_vehicle_id BIGINT,
    p_employee_id BIGINT,
    p_start_time TIMESTAMPTZ,
    p_end_time TIMESTAMPTZ,
    p_reason TEXT,
    p_comment TEXT DEFAULT NULL
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_appointment_id BIGINT;
BEGIN
    IF p_start_time IS NULL OR p_end_time IS NULL
       OR p_start_time < now() OR p_end_time <= p_start_time THEN
        RAISE EXCEPTION 'Укажите корректный будущий интервал записи';
    END IF;

    IF p_reason IS NULL OR btrim(p_reason) = '' THEN
        RAISE EXCEPTION 'Причина обращения не может быть пустой';
    END IF;

    -- Блокировка защищает от одновременного изменения статуса сотрудника.
    PERFORM 1 FROM public.employee
    WHERE id = p_employee_id AND status = 'active'
    FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Сотрудник % не существует или уволен', p_employee_id;
    END IF;

    -- Принадлежность автомобиля и отсутствие пересечения записей
    -- обеспечивают составной FOREIGN KEY и EXCLUDE из V001.
    INSERT INTO public.appointment (
        client_id, vehicle_id, employee_id, start_time, end_time, reason, comment
    ) VALUES (
        p_client_id, p_vehicle_id, p_employee_id,
        p_start_time, p_end_time, p_reason, p_comment
    ) RETURNING id INTO v_appointment_id;

    RETURN v_appointment_id;
END;
$$;

-- 5. Регистрация успешного платежа. Возвращает id платежа.
CREATE OR REPLACE FUNCTION public.register_payment(
    p_order_id BIGINT,
    p_amount NUMERIC,
    p_method TEXT,
    p_transaction_number TEXT DEFAULT NULL,
    p_comment TEXT DEFAULT NULL
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_status TEXT;
    v_debt NUMERIC;
    v_payment_id BIGINT;
BEGIN
    IF p_amount IS NULL OR p_amount <= 0
       OR p_amount IN ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric)
       OR p_amount <> round(p_amount, 2) THEN
        RAISE EXCEPTION 'Сумма должна быть положительной, с точностью до копеек';
    END IF;

    IF p_method IS NULL OR p_method NOT IN ('cash', 'card', 'transfer') THEN
        RAISE EXCEPTION 'Недопустимый способ оплаты: %', p_method;
    END IF;

    -- Все управляемые изменения состава заказа и платежей используют
    -- эту же блокировку строки заказа. Проверка долга выполняется после неё.
    SELECT status INTO v_status
    FROM public.repair_order
    WHERE id = p_order_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Заказ % не найден', p_order_id;
    END IF;
    IF v_status IN ('cancelled', 'issued') THEN
        RAISE EXCEPTION 'Нельзя зарегистрировать платёж для заказа в статусе %', v_status;
    END IF;

    v_debt := public.calculate_order_debt(p_order_id);
    IF p_amount > v_debt THEN
        RAISE EXCEPTION 'Сумма платежа % превышает задолженность %', p_amount, v_debt;
    END IF;

    INSERT INTO public.payment (
        repair_order_id, amount, method, status, transaction_number, comment
    ) VALUES (
        p_order_id, p_amount, p_method, 'paid', p_transaction_number, p_comment
    ) RETURNING id INTO v_payment_id;

    RETURN v_payment_id;
END;
$$;

-- 6. Создание заказ-наряда. Связи с клиентом и автомобилем проверяют FK.
CREATE OR REPLACE FUNCTION public.create_repair_order(
    p_order_number TEXT, p_client_id BIGINT, p_vehicle_id BIGINT,
    p_employee_id BIGINT, p_mileage INTEGER, p_problem TEXT,
    p_appointment_id BIGINT DEFAULT NULL,
    p_planned_end TIMESTAMPTZ DEFAULT NULL
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_order_number IS NULL OR btrim(p_order_number) = ''
       OR p_problem IS NULL OR btrim(p_problem) = '' THEN
        RAISE EXCEPTION 'Номер заказа и описание проблемы обязательны';
    END IF;
    PERFORM 1 FROM public.employee
    WHERE id = p_employee_id AND status = 'active' FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Ответственный сотрудник не найден или уволен';
    END IF;
    IF p_appointment_id IS NOT NULL THEN
        PERFORM 1 FROM public.appointment
        WHERE id = p_appointment_id AND client_id = p_client_id
          AND vehicle_id = p_vehicle_id AND status <> 'cancelled' FOR SHARE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Запись отменена, не найдена или не соответствует клиенту и автомобилю';
        END IF;
    END IF;
    INSERT INTO public.repair_order (
        order_number, client_id, vehicle_id, employee_id, mileage, problem,
        appointment_id, planned_end
    ) VALUES (
        p_order_number, p_client_id, p_vehicle_id, p_employee_id, p_mileage,
        p_problem, p_appointment_id, p_planned_end
    ) RETURNING id INTO v_id;
    RETURN v_id;
END;
$$;

-- 7. Вспомогательная функция: блокировка заказа и проверка его состояния.
-- Все изменения состава и платежей используют одну строку для сериализации.
CREATE OR REPLACE FUNCTION public.lock_editable_order(p_order_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_status TEXT;
BEGIN
    SELECT status INTO v_status FROM public.repair_order
    WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Заказ % не найден', p_order_id;
    END IF;
    IF v_status NOT IN ('created', 'diagnostics', 'in_progress', 'waiting_parts') THEN
        RAISE EXCEPTION 'Состав заказа в статусе % изменять нельзя', v_status;
    END IF;
END;
$$;

-- 8. Добавление услуги: проверка сотрудника, допуска и актуальности услуги.
CREATE OR REPLACE FUNCTION public.add_service_to_order(
    p_order_id BIGINT, p_service_id BIGINT, p_employee_id BIGINT,
    p_quantity INTEGER DEFAULT 1
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_price NUMERIC;
BEGIN
    PERFORM public.lock_editable_order(p_order_id);
    SELECT s.base_price INTO v_price FROM public.service s
    WHERE s.id = p_service_id AND s.status = 'active' FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Услуга не найдена или неактивна';
    END IF;
    PERFORM 1 FROM public.employee e
    JOIN public.employee_service es ON es.employee_id = e.id
    WHERE e.id = p_employee_id AND e.status = 'active'
      AND es.service_id = p_service_id FOR SHARE OF e, es;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Сотрудник уволен, не найден или не имеет допуска';
    END IF;
    INSERT INTO public.repair_order_service
        (repair_order_id, service_id, employee_id, quantity, unit_price)
    VALUES (p_order_id, p_service_id, p_employee_id, p_quantity, v_price);
END;
$$;

-- 9. Триггерная функция склада. Положительная разница означает списание,
-- отрицательная — возврат. Цена фиксируется при INSERT.
CREATE OR REPLACE FUNCTION public.update_spare_part_stock()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id BIGINT;
    v_part_id BIGINT;
    v_unit TEXT;
    v_price NUMERIC;
    v_delta NUMERIC;
    v_old_total NUMERIC := 0;
    v_new_total NUMERIC := 0;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.repair_order_id IS DISTINCT FROM OLD.repair_order_id
           OR NEW.spare_part_id IS DISTINCT FROM OLD.spare_part_id
           OR NEW.unit_price IS DISTINCT FROM OLD.unit_price THEN
            RAISE EXCEPTION 'Ключи и зафиксированную цену позиции изменять нельзя';
        END IF;
    END IF;
    IF TG_OP = 'DELETE' THEN
        v_order_id := OLD.repair_order_id;
        v_part_id := OLD.spare_part_id;
        v_delta := -OLD.quantity;
        v_old_total := OLD.line_total;
    ELSE
        v_order_id := NEW.repair_order_id;
        v_part_id := NEW.spare_part_id;
        IF NEW.quantity IS NULL OR NEW.quantity <= 0
           OR NEW.quantity IN ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric) THEN
            RAISE EXCEPTION 'Количество должно быть положительным числом';
        END IF;
        IF TG_OP = 'UPDATE' THEN
            v_delta := NEW.quantity - OLD.quantity;
            v_old_total := OLD.line_total;
        ELSE
            v_delta := NEW.quantity;
        END IF;
    END IF;

    PERFORM public.lock_editable_order(v_order_id);
    SELECT unit, unit_price INTO v_unit, v_price FROM public.spare_part
    WHERE id = v_part_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Запчасть % не найдена', v_part_id;
    END IF;
    IF TG_OP <> 'DELETE' THEN
        IF v_unit IN ('шт.', 'комплект') AND NEW.quantity <> trunc(NEW.quantity) THEN
            RAISE EXCEPTION 'Для штучных товаров необходимо целое количество';
        END IF;
        IF TG_OP = 'INSERT' THEN
            NEW.unit_price := v_price;
        END IF;
        -- GENERATED line_total в BEFORE-триггере ещё не вычислен.
        v_new_total := round(NEW.quantity * NEW.unit_price, 2);
    END IF;
    IF public.calculate_order_total(v_order_id) - v_old_total + v_new_total
       < public.calculate_order_paid(v_order_id) THEN
        RAISE EXCEPTION 'Изменение состава привело бы к переплате';
    END IF;
    UPDATE public.spare_part
    SET stock_quantity = stock_quantity - v_delta
    WHERE id = v_part_id AND stock_quantity >= v_delta;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Недостаточно запчастей на складе (id=%)', v_part_id;
    END IF;
    IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_update_spare_part_stock ON public.repair_order_part;
CREATE TRIGGER trg_update_spare_part_stock
BEFORE INSERT OR UPDATE OR DELETE ON public.repair_order_part
FOR EACH ROW EXECUTE FUNCTION public.update_spare_part_stock();

-- 10. Добавление запчасти. Остаток изменяет только триггер, не функция.
CREATE OR REPLACE FUNCTION public.add_part_to_order(
    p_order_id BIGINT, p_spare_part_id BIGINT, p_quantity NUMERIC
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM public.lock_editable_order(p_order_id);
    IF p_quantity IS NULL OR p_quantity <= 0
       OR p_quantity IN ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric)
       OR p_quantity <> round(p_quantity, 3) THEN
        RAISE EXCEPTION 'Количество должно быть положительным, до трёх знаков после запятой';
    END IF;
    -- Цена 0 здесь является техническим значением: BEFORE-триггер
    -- всегда подставляет цену справочника до проверок и записи строки.
    INSERT INTO public.repair_order_part
        (repair_order_id, spare_part_id, quantity, unit_price)
    VALUES (p_order_id, p_spare_part_id, p_quantity, 0);
END;
$$;

-- 11. Изменение количества запчасти: триггер учитывает разницу остатков.
CREATE OR REPLACE FUNCTION public.set_order_part_quantity(
    p_order_id BIGINT, p_spare_part_id BIGINT, p_quantity NUMERIC
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM public.lock_editable_order(p_order_id);
    IF p_quantity IS NULL OR p_quantity <= 0
       OR p_quantity IN ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric)
       OR p_quantity <> round(p_quantity, 3) THEN
        RAISE EXCEPTION 'Некорректное количество запчастей';
    END IF;
    UPDATE public.repair_order_part SET quantity = p_quantity
    WHERE repair_order_id = p_order_id AND spare_part_id = p_spare_part_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Позиция запчасти не найдена'; END IF;
END;
$$;

-- 12. Удаление запчасти: возврат остатка выполняет триггер.
CREATE OR REPLACE FUNCTION public.remove_part_from_order(
    p_order_id BIGINT, p_spare_part_id BIGINT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM public.lock_editable_order(p_order_id);
    DELETE FROM public.repair_order_part
    WHERE repair_order_id = p_order_id AND spare_part_id = p_spare_part_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Позиция запчасти не найдена'; END IF;
END;
$$;

-- 13. Служебная привязка учётной записи БД к сотруднику.
-- Настраивается администратором после заполнения employee.
-- Не является сущностью предметной области и не входит в public.
CREATE SCHEMA IF NOT EXISTS auto_security;
REVOKE ALL ON SCHEMA auto_security FROM PUBLIC;
CREATE TABLE IF NOT EXISTS auto_security.employee_login (
    login_name NAME PRIMARY KEY,
    employee_id BIGINT NOT NULL UNIQUE REFERENCES public.employee(id)
);
REVOKE ALL ON TABLE auto_security.employee_login FROM PUBLIC;

CREATE OR REPLACE FUNCTION public.current_employee_id()
RETURNS BIGINT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    SELECT e.id INTO v_id
    FROM auto_security.employee_login l
    JOIN public.employee e ON e.id = l.employee_id
    WHERE l.login_name = session_user AND e.status = 'active';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Для учётной записи % не назначен действующий сотрудник', session_user;
    END IF;
    RETURN v_id;
END;
$$;

-- 14. Проверка начального статуса и допустимых переходов заказа.
CREATE OR REPLACE FUNCTION public.validate_order_status()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status IS DISTINCT FROM 'created' THEN
            RAISE EXCEPTION 'Новый заказ должен иметь статус created';
        END IF;
        RETURN NEW;
    END IF;
    IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
        RETURN NEW;
    END IF;
    IF NOT COALESCE((CASE OLD.status
        WHEN 'created' THEN NEW.status IN ('diagnostics', 'in_progress', 'cancelled')
        WHEN 'diagnostics' THEN NEW.status IN ('in_progress', 'cancelled')
        WHEN 'in_progress' THEN NEW.status IN ('waiting_parts', 'completed')
        WHEN 'waiting_parts' THEN NEW.status = 'in_progress'
        WHEN 'completed' THEN NEW.status = 'issued'
        ELSE FALSE
    END), FALSE) THEN
        RAISE EXCEPTION 'Недопустимый переход: % -> %', OLD.status, NEW.status;
    END IF;

    IF NEW.status = 'completed' THEN
        IF NEW.actual_end IS NULL OR NEW.actual_end > now() THEN
            RAISE EXCEPTION 'Необходимо указать фактическое время завершения не позже текущего';
        END IF;
        IF NOT EXISTS (SELECT 1 FROM public.repair_order_service
                       WHERE repair_order_id = OLD.id)
           OR EXISTS (SELECT 1 FROM public.repair_order_service
                      WHERE repair_order_id = OLD.id AND status <> 'done') THEN
            RAISE EXCEPTION 'Для завершения заказа все работы должны быть выполнены';
        END IF;
    ELSIF NEW.status = 'issued' THEN
        IF public.calculate_order_debt(OLD.id) <> 0 THEN
            RAISE EXCEPTION 'Выдача разрешена только после полной оплаты';
        END IF;
    ELSIF NEW.status = 'cancelled' THEN
        IF public.calculate_order_paid(OLD.id) <> 0
           OR EXISTS (SELECT 1 FROM public.repair_order_service
                      WHERE repair_order_id = OLD.id AND status <> 'pending')
           OR EXISTS (SELECT 1 FROM public.repair_order_part
                      WHERE repair_order_id = OLD.id) THEN
            RAISE EXCEPTION 'Отмена возможна до начала работ, без оплаты и после возврата запчастей';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validate_order_status ON public.repair_order;
CREATE TRIGGER trg_validate_order_status
BEFORE INSERT OR UPDATE OF status ON public.repair_order
FOR EACH ROW EXECUTE FUNCTION public.validate_order_status();

-- 15. Автоматический аудит создания и изменения статуса.
CREATE OR REPLACE FUNCTION public.record_order_status_history()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_old_status TEXT;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.status IS NOT DISTINCT FROM OLD.status THEN RETURN NEW; END IF;
        v_old_status := OLD.status;
    END IF;
    INSERT INTO public.order_status_history
        (repair_order_id, old_status, new_status, employee_id)
    VALUES (NEW.id, v_old_status, NEW.status, public.current_employee_id());
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_order_status_history ON public.repair_order;
CREATE TRIGGER trg_order_status_history
AFTER INSERT OR UPDATE OF status ON public.repair_order
FOR EACH ROW EXECUTE FUNCTION public.record_order_status_history();

-- 16. Управляемое изменение статуса; отмена имеет отдельную операцию.
CREATE OR REPLACE FUNCTION public.change_order_status(
    p_order_id BIGINT, p_new_status TEXT, p_result TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_old_status TEXT;
BEGIN
    PERFORM public.current_employee_id();
    SELECT status INTO v_old_status FROM public.repair_order
    WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Заказ % не найден', p_order_id; END IF;
    IF p_new_status IS NULL OR p_new_status = 'cancelled' THEN
        RAISE EXCEPTION 'Укажите статус; для отмены используется cancel_order';
    END IF;
    IF p_new_status = v_old_status THEN RETURN; END IF;
    UPDATE public.repair_order
    SET status = p_new_status,
        actual_end = CASE WHEN p_new_status = 'completed' THEN now() ELSE actual_end END,
        result = COALESCE(p_result, result)
    WHERE id = p_order_id;
END;
$$;

-- 17. Изменение состояния конкретной работы.
CREATE OR REPLACE FUNCTION public.set_order_service_status(
    p_order_id BIGINT, p_service_id BIGINT, p_new_status TEXT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_old_status TEXT;
    v_order_status TEXT;
BEGIN
    PERFORM public.lock_editable_order(p_order_id);
    SELECT status INTO v_order_status FROM public.repair_order WHERE id = p_order_id;
    SELECT status INTO v_old_status FROM public.repair_order_service
    WHERE repair_order_id = p_order_id AND service_id = p_service_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Работа не найдена'; END IF;
    IF p_new_status = v_old_status THEN RETURN; END IF;
    IF v_order_status NOT IN ('diagnostics', 'in_progress') THEN
        RAISE EXCEPTION 'Работу можно выполнять на этапах диагностики или ремонта';
    END IF;
    IF NOT COALESCE((v_old_status = 'pending' AND p_new_status = 'in_progress')
           OR (v_old_status = 'in_progress' AND p_new_status = 'done'), FALSE) THEN
        RAISE EXCEPTION 'Недопустимое изменение статуса работы: % -> %', v_old_status, p_new_status;
    END IF;
    UPDATE public.repair_order_service SET status = p_new_status
    WHERE repair_order_id = p_order_id AND service_id = p_service_id;
END;
$$;

-- 18. Отмена заказа: возвращаем запчасти до смены статуса.
CREATE OR REPLACE FUNCTION public.cancel_order(p_order_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_status TEXT;
    v_part_id BIGINT;
BEGIN
    PERFORM public.current_employee_id();
    SELECT status INTO v_status FROM public.repair_order
    WHERE id = p_order_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Заказ % не найден', p_order_id; END IF;
    IF v_status NOT IN ('created', 'diagnostics')
       OR public.calculate_order_paid(p_order_id) <> 0
       OR EXISTS (SELECT 1 FROM public.repair_order_service
                  WHERE repair_order_id = p_order_id AND status <> 'pending') THEN
        RAISE EXCEPTION 'Отмена допустима только до начала работ и без успешных платежей';
    END IF;
    -- Единый порядок блокировки запчастей уменьшает риск взаимных блокировок.
    FOR v_part_id IN SELECT spare_part_id FROM public.repair_order_part
                     WHERE repair_order_id = p_order_id ORDER BY spare_part_id
    LOOP
        DELETE FROM public.repair_order_part
        WHERE repair_order_id = p_order_id AND spare_part_id = v_part_id;
    END LOOP;
    UPDATE public.repair_order SET status = 'cancelled' WHERE id = p_order_id;
END;
$$;

-- 19. Полный возврат успешного платежа. Частичный возврат не поддерживается.
CREATE OR REPLACE FUNCTION public.refund_payment(p_payment_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id BIGINT;
    v_status TEXT;
BEGIN
    SELECT repair_order_id INTO v_order_id FROM public.payment WHERE id = p_payment_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Платёж не найден'; END IF;
    SELECT status INTO v_status FROM public.repair_order WHERE id = v_order_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Заказ не найден'; END IF;
    IF v_status IN ('issued', 'cancelled') THEN
        RAISE EXCEPTION 'Возврат по выданному или отменённому заказу не предусмотрен';
    END IF;
    UPDATE public.payment SET status = 'refunded'
    WHERE id = p_payment_id AND repair_order_id = v_order_id AND status = 'paid';
    IF NOT FOUND THEN RAISE EXCEPTION 'Возврат возможен только для успешного платежа'; END IF;
END;
$$;

-- 20. Изменение количества работы с проверкой задолженности.
CREATE OR REPLACE FUNCTION public.set_order_service_quantity(
    p_order_id BIGINT, p_service_id BIGINT, p_quantity INTEGER
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_price NUMERIC;
    v_old_total NUMERIC;
BEGIN
    PERFORM public.lock_editable_order(p_order_id);
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Количество должно быть положительным';
    END IF;
    SELECT unit_price, line_total INTO v_price, v_old_total FROM public.repair_order_service
    WHERE repair_order_id = p_order_id AND service_id = p_service_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Работа не найдена'; END IF;
    IF public.calculate_order_total(p_order_id) - v_old_total + round(v_price * p_quantity, 2)
       < public.calculate_order_paid(p_order_id) THEN
        RAISE EXCEPTION 'Изменение состава привело бы к переплате';
    END IF;
    UPDATE public.repair_order_service SET quantity = p_quantity
    WHERE repair_order_id = p_order_id AND service_id = p_service_id;
END;
$$;

-- 21. Удаление ещё не начатой работы из заказа.
CREATE OR REPLACE FUNCTION public.remove_service_from_order(
    p_order_id BIGINT, p_service_id BIGINT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_total NUMERIC;
    v_status TEXT;
BEGIN
    PERFORM public.lock_editable_order(p_order_id);
    SELECT line_total, status INTO v_total, v_status FROM public.repair_order_service
    WHERE repair_order_id = p_order_id AND service_id = p_service_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Работа не найдена'; END IF;
    IF v_status <> 'pending' THEN RAISE EXCEPTION 'Начатую работу удалять нельзя'; END IF;
    IF public.calculate_order_total(p_order_id) - v_total < public.calculate_order_paid(p_order_id) THEN
        RAISE EXCEPTION 'Удаление работы привело бы к переплате';
    END IF;
    DELETE FROM public.repair_order_service
    WHERE repair_order_id = p_order_id AND service_id = p_service_id;
END;
$$;

-- 22. Назначение другого исполнителя для ещё не начатой работы.
CREATE OR REPLACE FUNCTION public.assign_order_service_employee(
    p_order_id BIGINT, p_service_id BIGINT, p_employee_id BIGINT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    PERFORM public.lock_editable_order(p_order_id);
    PERFORM 1 FROM public.service WHERE id = p_service_id AND status = 'active' FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Услуга неактивна или не найдена'; END IF;
    PERFORM 1 FROM public.employee e
    JOIN public.employee_service es ON es.employee_id = e.id
    WHERE e.id = p_employee_id AND e.status = 'active' AND es.service_id = p_service_id
    FOR SHARE OF e, es;
    IF NOT FOUND THEN RAISE EXCEPTION 'Сотрудник уволен или не имеет допуска'; END IF;
    UPDATE public.repair_order_service SET employee_id = p_employee_id
    WHERE repair_order_id = p_order_id AND service_id = p_service_id AND status = 'pending';
    IF NOT FOUND THEN RAISE EXCEPTION 'Работа не найдена или уже начата'; END IF;
END;
$$;

-- 23. Изменение статуса записи на обслуживание.
CREATE OR REPLACE FUNCTION public.set_appointment_status(p_appointment_id BIGINT, p_new_status TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    v_old_status TEXT;
BEGIN
    SELECT status INTO v_old_status FROM public.appointment
    WHERE id = p_appointment_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Запись не найдена'; END IF;
    IF p_new_status = v_old_status THEN RETURN; END IF;
    IF NOT COALESCE((v_old_status = 'pending' AND p_new_status IN ('confirmed', 'cancelled'))
        OR (v_old_status = 'confirmed' AND p_new_status IN ('completed', 'cancelled')), FALSE) THEN
        RAISE EXCEPTION 'Недопустимый переход статуса записи';
    END IF;
    IF p_new_status = 'cancelled' AND EXISTS (
        SELECT 1 FROM public.repair_order WHERE appointment_id = p_appointment_id AND status <> 'cancelled'
    ) THEN RAISE EXCEPTION 'Нельзя отменить запись с действующим заказом'; END IF;
    UPDATE public.appointment SET status = p_new_status WHERE id = p_appointment_id;
END;
$$;

-- 24. Назначение руководителя без циклического подчинения.
CREATE OR REPLACE FUNCTION public.set_employee_manager(p_employee_id BIGINT, p_manager_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    -- Сериализуем изменения иерархии (включая конкурентное назначение).
    LOCK TABLE public.employee IN SHARE ROW EXCLUSIVE MODE;
    IF NOT EXISTS (SELECT 1 FROM public.employee WHERE id = p_employee_id) THEN
        RAISE EXCEPTION 'Сотрудник не найден';
    END IF;
    IF p_manager_id IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM public.employee WHERE id = p_manager_id AND status = 'active') THEN
            RAISE EXCEPTION 'Руководитель не найден или уволен';
        END IF;
        IF EXISTS (
            WITH RECURSIVE managers(id, manager_id) AS (
                SELECT id, manager_id FROM public.employee WHERE id = p_manager_id
                UNION
                SELECT e.id, e.manager_id FROM public.employee e JOIN managers m ON e.id = m.manager_id
            ) SELECT 1 FROM managers WHERE id = p_employee_id
        ) THEN RAISE EXCEPTION 'Циклическое подчинение запрещено'; END IF;
    END IF;
    UPDATE public.employee SET manager_id = p_manager_id WHERE id = p_employee_id;
END;
$$;

-- До V005 функции доступны владельцу; прикладные роли получат только нужные права.
-- Не отзываем права на функции расширения btree_gist.
DO $$
DECLARE r RECORD;
BEGIN
    FOR r IN SELECT p.oid::regprocedure AS signature FROM pg_proc p
        WHERE p.pronamespace = 'public'::regnamespace
          AND p.proname IN (
            'calculate_order_total','calculate_order_paid','calculate_order_debt',
            'create_appointment','register_payment','create_repair_order','lock_editable_order',
            'add_service_to_order','update_spare_part_stock','add_part_to_order',
            'set_order_part_quantity','remove_part_from_order','current_employee_id',
            'validate_order_status','record_order_status_history','change_order_status',
            'set_order_service_status','cancel_order','refund_payment','set_order_service_quantity',
            'remove_service_from_order','assign_order_service_employee','set_appointment_status',
            'set_employee_manager'
          )
    LOOP
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC', r.signature);
    END LOOP;
END;
$$;

COMMIT;
