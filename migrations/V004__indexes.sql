-- V004__indexes.sql — индексы для трёх сценариев оптимизации (раздел 4.1).
-- Применять после V001–V003. Перед первым применением сохранить планы без этих индексов.
BEGIN;

-- 1. История заказов автомобиля: фильтрация по автомобилю и периоду,
--    сортировка по дате создания от новых к старым.
CREATE INDEX IF NOT EXISTS idx_repair_order_vehicle_created
    ON public.repair_order (vehicle_id, created_at DESC);

-- 2. Расписание конкретного сотрудника за выбранный период.
CREATE INDEX IF NOT EXISTS idx_appointment_employee_start
    ON public.appointment (employee_id, start_time);

-- 3. Поиск платежей по заказу и статусу.
CREATE INDEX IF NOT EXISTS idx_payment_order_status
    ON public.payment (repair_order_id, status);

COMMIT;
