-- Проверки на демонстрационных данных после 01_demo_data.sql.
-- Изменения тестов откатываются; исходный набор остаётся неизменным.
BEGIN;
DO $$
DECLARE
    v_order BIGINT; v_part BIGINT; v_service BIGINT; v_payment BIGINT;
    v_stock NUMERIC; v_history BIGINT; v_failed BOOLEAN;
BEGIN
    SELECT id INTO STRICT v_order FROM public.repair_order WHERE order_number='DEMO-002';
    SELECT id,stock_quantity INTO STRICT v_part,v_stock FROM public.spare_part WHERE sku='DEMO-PADS';
    SELECT id INTO STRICT v_service FROM public.service WHERE name='Замена тормозных колодок';
    SELECT count(*) INTO v_history FROM public.order_status_history WHERE repair_order_id=v_order;

    -- 1. Слишком большая оплата отклоняется.
    v_failed := FALSE;
    BEGIN
        PERFORM public.register_payment(v_order,3701,'cash');
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%превышает задолженность%' THEN RAISE; END IF;
        v_failed := TRUE;
    END;
    IF NOT v_failed THEN RAISE EXCEPTION 'Тест 1: переплата разрешена'; END IF;
    RAISE NOTICE 'Тест 1 OK: переплата запрещена';

    -- 2. Слишком большое количество деталей отклоняется.
    v_failed := FALSE;
    BEGIN
        PERFORM public.set_order_part_quantity(v_order,v_part,v_stock+2);
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Недостаточно запчастей%' THEN RAISE; END IF;
        v_failed := TRUE;
    END;
    IF NOT v_failed OR (SELECT stock_quantity FROM public.spare_part WHERE id=v_part) IS DISTINCT FROM v_stock THEN
        RAISE EXCEPTION 'Тест 2: нарушение складской целостности';
    END IF;
    RAISE NOTICE 'Тест 2 OK: недостаток запчастей, остаток сохранён';

    -- 3. Увеличение и обратное уменьшение количества.
    PERFORM public.set_order_part_quantity(v_order,v_part,2);
    IF (SELECT stock_quantity FROM public.spare_part WHERE id=v_part) IS DISTINCT FROM v_stock-1 THEN
        RAISE EXCEPTION 'Тест 3: ошибка списания'; END IF;
    PERFORM public.set_order_part_quantity(v_order,v_part,1);
    IF (SELECT stock_quantity FROM public.spare_part WHERE id=v_part) IS DISTINCT FROM v_stock THEN
        RAISE EXCEPTION 'Тест 3: ошибка возврата'; END IF;
    RAISE NOTICE 'Тест 3 OK: изменение количества корректирует остаток';

    -- 4. Переход сразу к выдаче запрещён.
    v_failed := FALSE;
    BEGIN
        PERFORM public.change_order_status(v_order,'issued');
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE '%Недопустимый переход%' THEN RAISE; END IF;
        v_failed := TRUE;
    END;
    IF NOT v_failed OR (SELECT count(*) FROM public.order_status_history WHERE repair_order_id=v_order) <> v_history THEN
        RAISE EXCEPTION 'Тест 4: недопустимый переход или лишняя запись истории'; END IF;
    RAISE NOTICE 'Тест 4 OK: неверный переход запрещён';

    -- 5. Допустимые переходы создают ровно две записи истории.
    PERFORM public.change_order_status(v_order,'waiting_parts');
    PERFORM public.change_order_status(v_order,'in_progress');
    IF (SELECT count(*) FROM public.order_status_history WHERE repair_order_id=v_order) <> v_history+2 THEN
        RAISE EXCEPTION 'Тест 5: ошибка аудита'; END IF;
    RAISE NOTICE 'Тест 5 OK: история переходов записана';

    -- 6. Частичная оплата и возврат.
    v_payment := public.register_payment(v_order,100,'cash');
    IF public.calculate_order_debt(v_order) IS DISTINCT FROM 3600::numeric THEN RAISE EXCEPTION 'Тест 6: ошибка оплаты'; END IF;
    PERFORM public.refund_payment(v_payment);
    IF public.calculate_order_debt(v_order) IS DISTINCT FROM 3700::numeric THEN RAISE EXCEPTION 'Тест 6: ошибка возврата'; END IF;
    RAISE NOTICE 'Тест 6 OK: оплата и возврат корректны';
END;
$$;
ROLLBACK;
