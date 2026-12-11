"""Локальная интеграционная проверка. Поместить в app/check_app.py.
Запуск из корня: python app/check_app.py. Сервер runserver не нужен.
"""
import os
import secrets
import sys
from datetime import timedelta
from decimal import Decimal
from unittest.mock import patch

os.environ.setdefault('DJANGO_SETTINGS_MODULE', 'config.settings')
import django
django.setup()
from django.test import Client
from django.urls import reverse
from django.utils import timezone
from portal import views, db

ADMIN = 'auto_web_admin'
RECEPTION = 'auto_web_reception'
MECHANIC = 'auto_web_mechanic'
OFFICE_PAGES = set('clients vehicles appointments orders stock payments services employees admissions debts low_stock workload revenue popular'.split())
OFFICE_ACTIONS = set('client vehicle appointment appointment_status order add_service add_part part_quantity remove_part service_quantity remove_service assign order_status cancel work_status pay refund'.split())
ADMIN_ACTIONS = set('restock new_service admission new_employee manager new_part'.split())
ALL_PAGES = OFFICE_PAGES | {'salaries', 'my_work'}
ALL_ACTIONS = OFFICE_ACTIONS | ADMIN_ACTIONS | {'my_work'}
results = []

def check(label, fn):
    try:
        fn()
    except Exception as exc:
        results.append(False)
        print(f'FAIL | {label}: {type(exc).__name__}: {exc}', flush=True)
    else:
        results.append(True)
        print(f'PASS | {label}', flush=True)

def expect(value, message):
    if not value:
        raise AssertionError(message)

def status(response, code):
    expect(response.status_code == code, f'HTTP {response.status_code}, ожидался {code}')
    return response

def client():
    return Client(enforce_csrf_checks=True, HTTP_HOST='127.0.0.1')

def post(c, url, data):
    return c.post(url, data, HTTP_X_CSRFTOKEN=c.cookies['csrftoken'].value)

def login(c, name):
    status(c.get('/login/'), 200)
    status(post(c, '/login/', {'login':name, 'password':db.password_for(name)}), 302)
    expect(c.session.get('login') == name, 'Вход не выполнен')

def logged_out_checks():
    c = client()
    check('Гость: главная перенаправляет на вход', lambda: status(c.get('/'), 302))
    check('Гость: заказы недоступны', lambda: status(c.get('/list/orders/'), 302))
    check('Гость: форма входа доступна', lambda: status(c.get('/login/'), 200))
    check('CSRF: вход без токена запрещён', lambda: status(c.post('/login/', {'login':ADMIN, 'password':'wrong'}), 403))
    def wrong_password():
        status(c.get('/login/'), 200)
        r = status(post(c, '/login/', {'login':ADMIN, 'password':'not-the-password'}), 200)
        expect('Неверный логин или пароль.' in r.content.decode(), 'Нет сообщения о неверном пароле')
        expect(not c.session.get('login'), 'Вход выполнен с неверным паролем')
    check('Неверный пароль отклонён', wrong_password)

def role_checks(name, allowed_pages, allowed_actions):
    c = client()
    check(name+' / вход', lambda: login(c, name))
    if c.session.get('login') != name:
        return
    check(name+' / главная', lambda: status(c.get('/'), 302 if name==MECHANIC else 200))
    for page in sorted(ALL_PAGES):
        url = reverse('page', args=[page])
        check(name+' / страница '+page, lambda: status(c.get(url), 200 if page in allowed_pages else 403))
        if page in allowed_pages and views.PAGES[page][3]:
            check(name+' / поиск '+page, lambda: status(c.get(url, {'q':'DEMO%'}), 200))
    for action in sorted(ALL_ACTIONS):
        url = reverse('action', args=[action])
        check(name+' / форма '+action, lambda: status(c.get(url), 200 if action in allowed_actions else 403))
    if name != MECHANIC:
        def demo():
            row = db.query(name, "SELECT repair_order_id,total,paid,collectible_debt FROM public.v_order_payments WHERE order_number='DEMO-002'")[0]
            expect((row['total'],row['paid'],row['collectible_debt']) == (5700,2000,3700), 'Контрольные суммы DEMO-002 изменились')
            r = status(c.get(reverse('order_detail',args=[row['repair_order_id']])),200)
            expect('DEMO-002' in r.content.decode(), 'Не найдена карточка заказа')
        check(name+' / карточка DEMO-002',demo)
        def history():
            row = db.query(name, "SELECT vehicle_id FROM public.v_vehicle_service_history WHERE order_number='DEMO-001'")[0]
            r = status(c.get(reverse('vehicle_history',args=[row['vehicle_id']])),200)
            expect('DEMO-001' in r.content.decode(),'Не найдена история ремонта')
        check(name+' / история автомобиля',history)
        check(name+' / фильтр расписания',lambda: status(c.get('/list/appointments/',{'date':str(timezone.localdate())}),200))
        check(name+' / пагинация клиентов',lambda: status(c.get('/list/clients/',{'page':2}),200))
    else:
        def own():
            who = db.query(name,'SELECT public.current_employee_id() AS id')[0]['id']
            rows = db.query(name,'SELECT DISTINCT employee_id FROM auto_security.v_my_work')
            expect(bool(rows) and all(r['employee_id']==who for r in rows),'Работы не найдены или видны чужие')
        check(name+' / только свои работы',own)
        check(name+' / чужая операция POST запрещена',lambda: status(post(c,'/action/pay/',{}),403))
    if name == RECEPTION:
        check(name+' / пополнение склада POST запрещено',lambda: status(post(c,'/action/restock/',{}),403))
    check(name+' / выход GET запрещён',lambda: status(c.get('/logout/'),405))
    check(name+' / выход POST',lambda: status(post(c,'/logout/',{}),302))
    check(name+' / после выхода нет сессии',lambda: expect(not c.session.get('login'),'Сессия не очищена'))
    check(name+' / после выхода главная закрыта',lambda: status(c.get('/'),302))

def transaction_workflow():
    """Веб-формы, реальные SQL под приёмщиком, единая транзакция с SAVEPOINT.
    Подменяется только граница подключения, чтобы не фиксировать тестовые записи.
    """
    c=client(); login(c,RECEPTION)
    conn=db.connect(RECEPTION)
    def q(login_name, statement, params=()):
        expect(login_name==RECEPTION,'Неправильная роль SQL')
        with conn.transaction():
            return conn.execute(statement,params).fetchall()
    def e(login_name, statement, params=()):
        expect(login_name==RECEPTION,'Неправильная роль SQL')
        with conn.transaction():
            cur=conn.execute(statement,params)
            return cur.fetchone() if cur.description else None
    def submit(name, data, expected=302):
        r=post(c,reverse('action',args=[name]),data)
        if r.status_code != expected:
            # Не выводить тело HTML: в нём могут быть токены сессии/CSRF.
            raise AssertionError(f'Форма {name}: HTTP {r.status_code}, ожидался {expected}')
        return r
    def one(sql, args=()):
        return q(RECEPTION,sql,args)[0]
    try:
        # Явная внешняя транзакция; conn.transaction() далее создаёт SAVEPOINT.
        conn.execute('SELECT 1')
        with patch.object(views,'query',q), patch.object(views,'execute',e):
            token=secrets.token_hex(6).upper()
            phone='+799'+str(secrets.randbelow(10**8)).zfill(8)
            vin='WTEST'+token
            number='WEBTEST-'+token
            reception=one('SELECT public.current_employee_id() AS id')['id']
            service=one("SELECT s.id,s.base_price,es.employee_id FROM public.service s JOIN public.employee_service es ON es.service_id=s.id JOIN public.employee e ON e.id=es.employee_id WHERE s.name='Замена масла' AND e.status='active' ORDER BY es.employee_id LIMIT 1")
            part=one("SELECT id,stock_quantity,unit_price FROM public.spare_part WHERE sku='DEMO-OIL' AND stock_quantity>=1")
            submit('client',{'full_name':'Проверка WEB '+token,'phone':phone,'email':'web-'+token.lower()+'@example.test','address':'Казань'})
            cid=one('SELECT id FROM public.client WHERE phone=%s',(phone,))['id']
            submit('vehicle',{'client_id':cid,'brand':'Lada','model':'Vesta','production_year':2020,'vin':vin,'license_plate':'А123ВС116','engine_type':'бензин','engine_volume':'1.60'})
            vid=one('SELECT id FROM public.vehicle WHERE vin=%s',(vin,))['id']
            start=timezone.localtime()+timedelta(days=400)
            submit('appointment',{'client_id':cid,'vehicle_id':vid,'employee_id':reception,'start_time':start.strftime('%Y-%m-%dT%H:%M'),'end_time':(start+timedelta(minutes=30)).strftime('%Y-%m-%dT%H:%M'),'reason':'Проверка WEB'})
            aid=one('SELECT id FROM public.appointment WHERE client_id=%s',(cid,))['id']
            submit('appointment_status',{'appointment_id':aid,'status':'confirmed'})
            expect(one('SELECT status FROM public.appointment WHERE id=%s',(aid,))['status']=='confirmed','Запись не подтверждена')
            submit('order',{'order_number':number,'client_id':cid,'vehicle_id':vid,'employee_id':reception,'mileage':10000,'problem':'Проверка WEB','appointment_id':aid})
            oid=one('SELECT id FROM public.repair_order WHERE order_number=%s',(number,))['id']
            submit('add_service',{'order_id':oid,'service_id':service['id'],'employee_id':service['employee_id'],'quantity':1})
            submit('add_part',{'order_id':oid,'part_id':part['id'],'quantity':'1'})
            expect(one('SELECT stock_quantity FROM public.spare_part WHERE id=%s',(part['id'],))['stock_quantity']==part['stock_quantity']-1,'Триггер склада не списал деталь')
            total=service['base_price']+part['unit_price']
            def totals(): return one('SELECT total,paid,collectible_debt FROM public.v_order_payments WHERE repair_order_id=%s',(oid,))
            expect(totals()['total']==total,'Неправильная стоимость заказа')
            submit('order_status',{'order_id':oid,'status':'in_progress'})
            submit('work_status',{'order_id':oid,'service_id':service['id'],'status':'in_progress'})
            submit('work_status',{'order_id':oid,'service_id':service['id'],'status':'done'})
            submit('order_status',{'order_id':oid,'status':'completed','result':'Проверка завершена'})
            submit('pay',{'order_id':oid,'amount':str(total+Decimal('1')),'method':'cash'},expected=200)
            expect(totals()['paid']==0,'Сверхоплата не отклонена')
            submit('order_status',{'order_id':oid,'status':'issued'},expected=200)
            expect(one('SELECT status FROM public.repair_order WHERE id=%s',(oid,))['status']=='completed','Выдача без оплаты не заблокирована')
            submit('pay',{'order_id':oid,'amount':str(total),'method':'cash'})
            expect(totals()['collectible_debt']==0,'Долг не погашен')
            submit('order_status',{'order_id':oid,'status':'issued'})
            expect(one('SELECT status FROM public.repair_order WHERE id=%s',(oid,))['status']=='issued','Заказ не выдан')
            history=q(RECEPTION,'SELECT new_status FROM public.order_status_history WHERE repair_order_id=%s ORDER BY id',(oid,))
            expect([r['new_status'] for r in history]==['created','in_progress','completed','issued'],'Некорректная история статусов')
            status(c.get(reverse('order_detail',args=[oid])),200)
            print('  Клиент → автомобиль → запись → заказ → работа → склад → оплата → выдача; сверхоплата и выдача без оплаты отклонены.',flush=True)
    finally:
        conn.rollback(); conn.close()
    expect(not db.query(RECEPTION,'SELECT id FROM public.repair_order WHERE order_number=%s',(number,)),'Тестовый заказ не откатился')
    expect(not db.query(RECEPTION,'SELECT id FROM public.client WHERE phone=%s',(phone,)),'Тестовый клиент не откатился')
    print('  Тестовые строки откатились; возможны пропуски ID (последовательности PostgreSQL не откатываются).',flush=True)

def role_write_workflow(name):
    """Проверить административное пополнение или действие механика с откатом."""
    c=client(); login(c,name)
    conn=db.connect(name)
    def q(login_name, statement, params=()):
        expect(login_name==name,'Неправильная роль SQL')
        with conn.transaction():
            return conn.execute(statement,params).fetchall()
    def e(login_name, statement, params=()):
        expect(login_name==name,'Неправильная роль SQL')
        with conn.transaction():
            cur=conn.execute(statement,params)
            return cur.fetchone() if cur.description else None
    try:
        conn.execute('SELECT 1')
        with patch.object(views,'query',q), patch.object(views,'execute',e):
            if name==ADMIN:
                before=q(name,"SELECT id,stock_quantity FROM public.spare_part WHERE sku='DEMO-OIL'")[0]
                status(post(c,'/action/restock/',{'part_id':before['id'],'quantity':'1'}),302)
                after=q(name,'SELECT stock_quantity FROM public.spare_part WHERE id=%s',(before['id'],))[0]
                expect(after['stock_quantity']==before['stock_quantity']+1,'Пополнение не выполнено')
            else:
                rows=q(name,"SELECT repair_order_id,service_id,work_status FROM auto_security.v_my_work WHERE order_status IN ('diagnostics','in_progress') AND work_status IN ('pending','in_progress') ORDER BY repair_order_id LIMIT 1")
                expect(bool(rows),'Нет подходящей незавершённой работы механика')
                before=rows[0]; next_status='in_progress' if before['work_status']=='pending' else 'done'
                data={'order_id':before['repair_order_id'],'service_id':before['service_id'],'status':next_status}
                status(post(c,'/action/my_work/',data),302)
                after=q(name,'SELECT work_status FROM auto_security.v_my_work WHERE repair_order_id=%s AND service_id=%s',(data['order_id'],data['service_id']))[0]
                expect(after['work_status']==next_status,'Статус работы не изменился')
    finally:
        conn.rollback(); conn.close()


def main():
    logged_out_checks()
    role_checks(ADMIN,OFFICE_PAGES|{'salaries'},OFFICE_ACTIONS|ADMIN_ACTIONS)
    role_checks(RECEPTION,OFFICE_PAGES,OFFICE_ACTIONS)
    role_checks(MECHANIC,{'my_work'},{'my_work'})
    check('Сквозной сценарий веб-форм с откатом',transaction_workflow)
    check('Администратор: пополнение склада с откатом',lambda: role_write_workflow(ADMIN))
    check('Механик: изменение своей работы с откатом',lambda: role_write_workflow(MECHANIC))
    print(f'\nИТОГ: {sum(results)}/{len(results)} PASS; {len(results)-sum(results)} FAIL',flush=True)
    return 0 if all(results) else 1

if __name__=='__main__':
    sys.exit(main())
