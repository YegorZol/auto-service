-- Очистка после ОБОИХ экспериментов. Выполнять только после проверки
-- результатов и завершения транзакций в обоих окнах. Под postgres.
BEGIN;
DO $$
DECLARE
    v_a bigint; v_b bigint; v_pay bigint; v_part bigint;
    v_orders bigint[];
    v_payment bigint;
BEGIN
    SELECT id INTO STRICT v_a FROM public.repair_order WHERE order_number='CONC-STOCK-A' AND problem='Тест конкуренции: склад A' AND status='created';
    SELECT id INTO STRICT v_b FROM public.repair_order WHERE order_number='CONC-STOCK-B' AND problem='Тест конкуренции: склад B' AND status='created';
    SELECT id INTO STRICT v_pay FROM public.repair_order WHERE order_number='CONC-PAY' AND problem='Тест конкуренции: оплата' AND status='created';
    SELECT id INTO STRICT v_part FROM public.spare_part WHERE sku='CONC-LAST-PART';
    v_orders := ARRAY[v_a,v_b,v_pay];
    -- Если результаты не совпали с ожидаемыми, ничего не удалять.
    IF (SELECT stock_quantity FROM public.spare_part WHERE id=v_part) IS DISTINCT FROM 0::numeric
       OR (SELECT quantity FROM public.repair_order_part WHERE repair_order_id=v_a AND spare_part_id=v_part) IS DISTINCT FROM 1::numeric
       OR EXISTS (SELECT 1 FROM public.repair_order_part WHERE spare_part_id=v_part AND repair_order_id<>v_a)
       OR EXISTS (SELECT 1 FROM public.repair_order_part WHERE repair_order_id=ANY(v_orders) AND (repair_order_id<>v_a OR spare_part_id<>v_part))
       OR (SELECT count(*) FROM public.payment WHERE repair_order_id=ANY(v_orders))<>1
       OR (SELECT count(*) FROM public.payment WHERE repair_order_id=v_pay AND status='paid' AND amount=1000)<>1
       OR public.calculate_order_debt(v_pay) IS DISTINCT FROM 500::numeric THEN
        RAISE EXCEPTION 'Результаты экспериментов отличаются от ожидаемых. Очистка отменена';
    END IF;
    PERFORM public.remove_part_from_order(v_a,v_part);
    IF (SELECT stock_quantity FROM public.spare_part WHERE id=v_part) IS DISTINCT FROM 1::numeric THEN
        RAISE EXCEPTION 'Ошибка возврата тестовой запчасти';
    END IF;
    SELECT id INTO STRICT v_payment FROM public.payment WHERE repair_order_id=v_pay;
    PERFORM public.refund_payment(v_payment);
    -- Только удаление специально созданных тестовых записей владельцем БД.
    DELETE FROM public.payment WHERE repair_order_id=ANY(v_orders);
    DELETE FROM public.repair_order_service WHERE repair_order_id=ANY(v_orders);
    DELETE FROM public.order_status_history WHERE repair_order_id=ANY(v_orders);
    DELETE FROM public.repair_order WHERE id=ANY(v_orders);
    DELETE FROM public.spare_part WHERE id=v_part;
    RAISE NOTICE 'Оба сценария подтверждены; временные тестовые записи удалены';
END $$;
COMMIT;
