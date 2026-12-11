-- Массовые СИНТЕТИЧЕСКИЕ данные для учебной базы auto_service.
-- После V001, V002 и 01_demo_data.sql. Выполнять целиком один раз владельцем БД.
-- Объёмы соответствуют разделу 3.1 курсовой: справочники меньше операционных таблиц.
-- Все количества указаны ДОПОЛНИТЕЛЬНО к демонстрационным данным.
-- Триггеры и ограничения включены. Вся загрузка атомарна.
BEGIN;
SET LOCAL statement_timeout = 0;

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.repair_order WHERE order_number = 'DEMO-001') THEN
        RAISE EXCEPTION 'Сначала выполните 01_demo_data.sql';
    END IF;
    IF EXISTS (SELECT 1 FROM public.client WHERE email LIKE 'load-client-%@example.test')
       OR EXISTS (SELECT 1 FROM public.repair_order WHERE order_number LIKE 'LOAD-%') THEN
        RAISE EXCEPTION 'Массовый набор уже загружен. Повторный запуск запрещён';
    END IF;
    PERFORM public.current_employee_id();
END;
$$;

-- 1. Клиенты (10 000). Уникальные синтетические контакты.
INSERT INTO public.client(full_name, phone, email, registration_date, address, notes)
SELECT (ARRAY['Иванов','Петров','Сидоров','Волков','Смирнов','Кузнецов','Попов','Соколов'])[(i-1)%8+1]
       || ' ' || (ARRAY['Алексей','Дмитрий','Иван','Сергей','Михаил','Андрей'])[(i-1)%6+1]
       || ' ' || (ARRAY['Игоревич','Сергеевич','Петрович','Андреевич','Олегович'])[(i-1)%5+1],
       '+791' || lpad(i::text,8,'0'), 'load-client-' || i || '@example.test',
       CURRENT_DATE-1000-(i%365), (ARRAY['Казань','Зеленодольск','Иннополис','Лаишево'])[(i-1)%4+1],
       'Синтетические данные LOAD-' || i
FROM generate_series(1,10000) AS g(i);
CREATE TEMP TABLE load_clients ON COMMIT DROP AS
SELECT substring(email FROM 'load-client-([0-9]+)@')::integer AS n,id
FROM public.client WHERE email LIKE 'load-client-%@example.test';
ALTER TABLE load_clients ADD PRIMARY KEY(n);

-- 2. Автомобили (15 000). Уникальные VIN и корректный формат номеров.
INSERT INTO public.vehicle(client_id,brand,model,production_year,vin,license_plate,color,engine_type,engine_volume)
SELECT c.id,
       (ARRAY['Lada','Kia','Hyundai','Toyota','Renault','Skoda'])[(i-1)%6+1],
       (ARRAY['Vesta','Rio','Solaris','Camry','Logan','Rapid'])[(i-1)%6+1],
       2000+i%25, 'XTS'||lpad(i::text,14,'0'),
       substr('АВЕКМНОРСТУХ',((i-1)/11988)%12+1,1)||lpad(((i-1)%999+1)::text,3,'0')||
       substr('АВЕКМНОРСТУХ',((i-1)/999)%12+1,1)||'А116',
       (ARRAY['белый','чёрный','серый','синий','красный'])[(i-1)%5+1],
       CASE WHEN i%5=0 THEN 'дизель' ELSE 'бензин' END,
       (ARRAY[1.4,1.6,1.8,2.0,2.5])[(i-1)%5+1]
FROM generate_series(1,15000) AS g(i)
JOIN load_clients c ON c.n=(i-1)%10000+1;
CREATE TEMP TABLE load_vehicles ON COMMIT DROP AS
SELECT substring(vin::text FROM 4)::integer AS n,id,client_id
FROM public.vehicle WHERE vin::text LIKE 'XTS%';
ALTER TABLE load_vehicles ADD PRIMARY KEY(n);

-- 3. Сотрудники (50): 40 исполнителей и 10 приёмщиков.
-- Руководитель — демо-администратор; исходные демонстрационные сотрудники сохранены.
INSERT INTO public.employee(full_name,position,phone,email,hire_date,salary,manager_id)
SELECT (ARRAY['Орлов','Козлов','Новиков','Фёдоров','Морозов','Васильев'])[(i-1)%6+1]
       || ' ' || (ARRAY['Александр','Артём','Никита','Максим','Олег','Роман','Павел'])[(i-1)%7+1] || ' Иванович',
       CASE WHEN i>40 THEN 'мастер-приёмщик' WHEN i>30 THEN 'диагност' ELSE 'механик' END,
       '+792'||lpad(i::text,8,'0'), 'load-employee-'||i||'@example.test',
       CURRENT_DATE-1000-i%365, 45000+(i%101)*500, public.current_employee_id()
FROM generate_series(1,50) AS g(i);
CREATE TEMP TABLE load_employees ON COMMIT DROP AS
SELECT substring(email FROM 'load-employee-([0-9]+)@')::integer AS n,id
FROM public.employee WHERE email LIKE 'load-employee-%@example.test';
ALTER TABLE load_employees ADD PRIMARY KEY(n);

-- 4. Услуги (100 вариантов работ) и запчасти (2 000 артикулов).
INSERT INTO public.service(name,category,description,base_price,duration_minutes)
SELECT (ARRAY['Диагностика узла','Плановое ТО','Ремонт узла','Шиномонтаж'])[(i-1)%4+1]
       || ' LOAD-'||lpad(i::text,5,'0'),
       (ARRAY['диагностика','техническое обслуживание','ремонт','шиномонтаж'])[(i-1)%4+1],
       'Учебный вариант услуги', 500+(i%151)*50, 15+(i%12)*15
FROM generate_series(1,100) AS g(i);
CREATE TEMP TABLE load_services ON COMMIT DROP AS
SELECT substring(name FROM 'LOAD-([0-9]+)$')::integer AS n,id,base_price
FROM public.service WHERE name LIKE '% LOAD-%';
ALTER TABLE load_services ADD PRIMARY KEY(n);

INSERT INTO public.spare_part(name,sku,manufacturer,category,unit_price,stock_quantity,min_stock,unit)
SELECT (ARRAY['Фильтр','Колодки','Масло','Подшипник','Свеча'])[(i-1)%5+1]||' LOAD-'||i,
       'LOAD-'||lpad(i::text,5,'0'), (ARRAY['Учебный производитель A','Учебный производитель B','Учебный производитель C'])[(i-1)%3+1],
       (ARRAY['фильтры','тормозная система','масла','подвеска','зажигание'])[(i-1)%5+1],
       100+(i%201)*25, 90+i%61, 10+i%51,
       CASE WHEN i%5=3 THEN 'л' ELSE 'шт.' END
FROM generate_series(1,2000) AS g(i);
CREATE TEMP TABLE load_parts ON COMMIT DROP AS
SELECT substring(sku FROM 6)::integer AS n,id,stock_quantity AS initial_stock
FROM public.spare_part WHERE sku LIKE 'LOAD-%';
ALTER TABLE load_parts ADD PRIMARY KEY(n);

-- 5. Допуски (300): три квалифицированных исполнителя на каждую из 100 услуг.
INSERT INTO public.employee_service(employee_id,service_id,qualification,admitted_on)
SELECT e.id,s.id,'допущен',CURRENT_DATE-900
FROM load_services s CROSS JOIN generate_series(0,2) AS g(k)
JOIN load_employees e ON e.n=(3*(s.n-1)+k)%40+1;

-- 6. Записи на обслуживание (30 000), первые 25 000 — исторические.
-- 10 приёмщиков, до 8 записей на каждого в день (08:00–15:30).
-- Исторические записи идут от недавних к старым, будущие — от ближайших к дальним.
-- Интервалы не пересекаются; ограничение EXCLUDE активно.
INSERT INTO public.appointment(client_id,vehicle_id,employee_id,start_time,end_time,reason,status,comment)
SELECT v.client_id,v.id,e.id,t.start_at,t.start_at+interval '30 minutes',
       (ARRAY['Плановое ТО','Диагностика','Ремонт','Замена расходников'])[(i-1)%4+1],
       CASE WHEN i<=25000 THEN 'completed' WHEN i%4=0 THEN 'pending' ELSE 'confirmed' END,
       'LOAD-'||i
FROM generate_series(1,30000) AS g(i)
JOIN load_vehicles v ON v.n=(i-1)%15000+1
JOIN load_employees e ON e.n=41+(i-1)%10
CROSS JOIN LATERAL (SELECT CASE WHEN i<=25000 THEN date_trunc('day',now())-interval '2 days'
      -((i-1)/80)*interval '1 day'+(8+((i-1)/10)%8)*interval '1 hour'
      ELSE date_trunc('day',now())+interval '2 days'+((i-25001)/80)*interval '1 day'
      +(8+((i-25001)/10)%8)*interval '1 hour' END AS start_at) t;
CREATE TEMP TABLE load_appointments ON COMMIT DROP AS
SELECT substring(comment FROM 6)::integer AS n,id,client_id,vehicle_id,employee_id,start_time
FROM public.appointment WHERE comment LIKE 'LOAD-%';
ALTER TABLE load_appointments ADD PRIMARY KEY(n);

-- 7. Заказ-наряды (25 000). Только начальный статус created.
-- Прямой INSERT владельцем нужен для моделирования прошлых дат, а не для приложения.
INSERT INTO public.repair_order(order_number,appointment_id,client_id,vehicle_id,employee_id,created_at,planned_end,mileage,problem)
SELECT 'LOAD-'||lpad(n::text,5,'0'),id,client_id,vehicle_id,employee_id,start_time,
       start_time+interval '3 hours',10000+(n*137)%250000,
       (ARRAY['Плановое обслуживание','Посторонний шум','Проверка двигателя','Износ деталей'])[(n-1)%4+1]
FROM load_appointments WHERE n<=25000;
CREATE TEMP TABLE load_orders ON COMMIT DROP AS
SELECT substring(order_number FROM 6)::integer AS n,id,created_at
FROM public.repair_order WHERE order_number LIKE 'LOAD-%';
ALTER TABLE load_orders ADD PRIMARY KEY(n);
CREATE UNIQUE INDEX ON load_orders(id);

-- 8. Работы (75 000): три разные услуги на заказ, цена из справочника,
-- исполнитель имеет допуск. Все заказы пока created; оплаты отсутствуют.
INSERT INTO public.repair_order_service(repair_order_id,service_id,employee_id,quantity,unit_price)
SELECT o.id,s.id,e.id,1+(o.n+k)%3,s.base_price
FROM load_orders o CROSS JOIN generate_series(0,2) AS g(k)
JOIN load_services s ON s.n=(3*(o.n-1)+k)%100+1
JOIN load_employees e ON e.n=(3*(s.n-1)+(o.n+k)%3)%40+1;

-- 9. Запчасти (50 000): 2 на каждый неотменённый заказ и 3 на 5 000 из них.
-- При 2 000 артикулах максимальный суммарный расход на артикул — 53 единицы;
-- начальный запас 90–150 единиц достаточен, некоторые остатки будут ниже min_stock.
-- Цена и остаток изменяются нашим BEFORE-триггером; вручную склад не списываем.
INSERT INTO public.repair_order_part(repair_order_id,spare_part_id,quantity,unit_price)
SELECT o.id,p.id,1+(o.n+k)%3,0
FROM load_orders o CROSS JOIN generate_series(0,2) AS g(k)
JOIN load_parts p ON p.n=(3*(o.n-1)+k)%2000+1
WHERE o.n>2500 AND (k<2 OR o.n<=7500);

-- 10. История статусов: автоматический аудит каждой операции, без отключения триггеров.
UPDATE public.repair_order r SET status='cancelled' FROM load_orders o WHERE r.id=o.id AND o.n<=2500;
UPDATE public.repair_order r SET status='diagnostics' FROM load_orders o WHERE r.id=o.id AND o.n>5000;
UPDATE public.repair_order r SET status='in_progress' FROM load_orders o WHERE r.id=o.id AND o.n>7500;
UPDATE public.repair_order r SET status='waiting_parts' FROM load_orders o
WHERE r.id=o.id AND (o.n BETWEEN 10001 AND 12500 OR o.n BETWEEN 15001 AND 20000);
UPDATE public.repair_order r SET status='in_progress' FROM load_orders o
WHERE r.id=o.id AND o.n BETWEEN 15001 AND 20000;
-- Работы выполняются только для заказов, дошедших до ремонта/диагностики.
UPDATE public.repair_order_service w SET status='in_progress' FROM load_orders o
WHERE w.repair_order_id=o.id AND o.n BETWEEN 5001 AND 10000 AND w.service_id=(
    SELECT min(w2.service_id) FROM public.repair_order_service w2 WHERE w2.repair_order_id=o.id);
UPDATE public.repair_order_service w SET status='done' FROM load_orders o
WHERE w.repair_order_id=o.id AND o.n>12500;
UPDATE public.repair_order r SET status='completed',
    actual_end=o.created_at+CASE WHEN o.n BETWEEN 15001 AND 20000 THEN interval '50 minutes' ELSE interval '30 minutes' END,
    result='Работы выполнены (учебный набор)'
FROM load_orders o WHERE r.id=o.id AND o.n>12500;

-- 11. Платежи (30 000). Суммы агрегируются отдельно, не перемножая строки.
CREATE TEMP TABLE load_totals ON COMMIT DROP AS
SELECT o.n,o.id,o.created_at, r.actual_end,
       coalesce(w.total,0)+coalesce(p.total,0) AS total
FROM load_orders o JOIN public.repair_order r ON r.id=o.id
LEFT JOIN (SELECT repair_order_id,sum(line_total) total FROM public.repair_order_service GROUP BY repair_order_id) w ON w.repair_order_id=o.id
LEFT JOIN (SELECT repair_order_id,sum(line_total) total FROM public.repair_order_part GROUP BY repair_order_id) p ON p.repair_order_id=o.id;
INSERT INTO public.payment(repair_order_id,amount,paid_at,method,status,transaction_number,comment)
SELECT id,CASE WHEN n>15000 THEN CASE WHEN k=1 THEN round(total/2,2) ELSE total-round(total/2,2) END
               WHEN n>12500 THEN round(total/4,2) ELSE round(total/3,2) END,
       coalesce(actual_end,created_at+interval '25 minutes')+k*interval '1 minute',
       (ARRAY['cash','card','transfer'])[(n+k)%3+1], 'paid','LOAD-PAY-'||n||'-'||k,'Синтетический платёж'
FROM load_totals CROSS JOIN generate_series(1,2) AS g(k)
WHERE n>7500 AND (k=1 OR n>12500);

-- Временный вспомогательный индекс ускоряет проверку оплаты при массовой выдаче.
-- Удаляется до COMMIT, чтобы не подменять эксперименты V004 с EXPLAIN.
CREATE INDEX load_payment_helper_idx ON public.payment(repair_order_id);
ANALYZE public.payment;
UPDATE public.repair_order r SET status='issued' FROM load_orders o WHERE r.id=o.id AND o.n>15000;
DROP INDEX public.load_payment_helper_idx;

-- 12. Синтетическая хронология: аудит реально сработал, но его время генерации
-- приводим к историческим датам моделируемых событий (только LOAD, владелец БД).
-- В обычной эксплуатации прямое изменение истории запрещается.
WITH timeline AS (
    SELECT h.id,o.created_at+(row_number() OVER (PARTITION BY h.repair_order_id ORDER BY h.id)-1)*interval '10 minutes' AS event_at
    FROM public.order_status_history h JOIN load_orders o ON o.id=h.repair_order_id
)
UPDATE public.order_status_history h SET changed_at=t.event_at FROM timeline t WHERE h.id=t.id;

-- 13. Самопроверка объёмов, склада, финансов и истории. Ошибка откатывает загрузку.
DO $$
BEGIN
    IF (SELECT count(*) FROM load_clients)<>10000 OR (SELECT count(*) FROM load_vehicles)<>15000
       OR (SELECT count(*) FROM load_employees)<>50 OR (SELECT count(*) FROM load_services)<>100
       OR (SELECT count(*) FROM load_parts)<>2000 OR (SELECT count(*) FROM load_appointments)<>30000
       OR (SELECT count(*) FROM load_orders)<>25000
       OR (SELECT count(*) FROM public.employee_service es JOIN load_services s ON s.id=es.service_id)<>300
       OR (SELECT count(*) FROM public.repair_order_service w JOIN load_orders o ON o.id=w.repair_order_id)<>75000
       OR (SELECT count(*) FROM public.repair_order_part p JOIN load_orders o ON o.id=p.repair_order_id)<>50000
       OR (SELECT count(*) FROM public.payment p JOIN load_orders o ON o.id=p.repair_order_id)<>30000
       OR (SELECT count(*) FROM public.order_status_history h JOIN load_orders o ON o.id=h.repair_order_id)<>100000
    THEN RAISE EXCEPTION 'Количество строк массового набора не совпало'; END IF;
    IF EXISTS (SELECT 1 FROM load_parts p JOIN public.spare_part s ON s.id=p.id
        LEFT JOIN (SELECT spare_part_id,sum(quantity) q FROM public.repair_order_part GROUP BY spare_part_id) x ON x.spare_part_id=p.id
        WHERE s.stock_quantity<>p.initial_stock-coalesce(x.q,0)) THEN RAISE EXCEPTION 'Остатки не согласованы'; END IF;
    IF EXISTS (SELECT 1 FROM load_totals t JOIN public.repair_order r ON r.id=t.id
        LEFT JOIN (SELECT repair_order_id,sum(amount) paid FROM public.payment WHERE status='paid' GROUP BY repair_order_id) p ON p.repair_order_id=t.id
        WHERE coalesce(p.paid,0)>t.total OR (r.status='issued' AND coalesce(p.paid,0)<>t.total))
    THEN RAISE EXCEPTION 'Платежи не согласованы'; END IF;
    IF EXISTS (SELECT 1 FROM load_orders o JOIN public.repair_order r ON r.id=o.id
        LEFT JOIN (SELECT DISTINCT ON (repair_order_id) repair_order_id,new_status
                   FROM public.order_status_history ORDER BY repair_order_id,id DESC) h ON h.repair_order_id=o.id
        WHERE h.new_status IS DISTINCT FROM r.status) THEN RAISE EXCEPTION 'История статусов не согласована'; END IF;
    IF EXISTS (SELECT 1 FROM public.repair_order_service w JOIN load_orders o ON o.id=w.repair_order_id
        LEFT JOIN public.employee_service es ON es.employee_id=w.employee_id AND es.service_id=w.service_id
        WHERE es.employee_id IS NULL) THEN RAISE EXCEPTION 'Отсутствует допуск исполнителя'; END IF;
    RAISE NOTICE 'Массовый набор создан: 337450 новых строк; объёмы, допуски, остатки, платежи и история проверены';
END;
$$;
COMMIT;
