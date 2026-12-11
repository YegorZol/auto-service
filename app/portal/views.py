from functools import wraps
from django.shortcuts import render, redirect
from django.http import Http404, HttpResponseForbidden
from django.contrib import messages
from django.utils.crypto import constant_time_compare
from django.views.decorators.http import require_http_methods, require_POST
from django.middleware.csrf import rotate_token
import psycopg
from .db import ACCOUNTS, OFFICE, ADMIN, MECHANIC, password_for, connect, query, execute
from .forms import LoginForm, ACTIONS, action_form

# Все запросы заданы разработчиком; параметры пользователя передаются отдельно.
# Название, роли, SELECT, условие поиска, сортировка, операции.
PAGES = {
 'clients': ('Клиенты', OFFICE, 'SELECT id,full_name,phone,email,address FROM public.client', "full_name ILIKE %s OR phone ILIKE %s", 'id', [('client','Новый клиент')]),
 'vehicles': ('Автомобили', OFFICE, 'SELECT vehicle_id,client_id,client_name,brand,model,vin,license_plate FROM public.v_client_vehicles WHERE vehicle_id IS NOT NULL', 'vin::text ILIKE %s OR license_plate ILIKE %s', 'vehicle_id', [('vehicle','Добавить автомобиль')]),
 'appointments': ('Расписание', OFFICE, 'SELECT appointment_id,start_time,end_time,status,client_name,brand,model,employee_name,employee_id,reason FROM public.v_appointment_schedule', 'client_name ILIKE %s OR status ILIKE %s', 'start_time DESC,appointment_id', [('appointment','Новая запись'),('appointment_status','Изменить статус')]),
 'orders': ('Заказ-наряды', OFFICE, 'SELECT o.id,o.order_number,o.status,c.full_name,v.brand,v.model,o.created_at FROM public.repair_order o JOIN public.client c ON c.id=o.client_id JOIN public.vehicle v ON v.id=o.vehicle_id', 'o.order_number ILIKE %s OR c.full_name ILIKE %s', "CASE WHEN o.order_number LIKE 'DEMO-%%' THEN 0 ELSE 1 END,o.id DESC", [('order','Создать заказ')]),
 'stock': ('Склад', OFFICE, 'SELECT id,sku,name,unit,stock_quantity,min_stock,unit_price FROM public.spare_part', 'sku ILIKE %s OR name ILIKE %s', 'id', [('restock','Пополнить склад'),('new_part','Добавить запчасть')]),
 'payments': ('Платежи', OFFICE, 'SELECT p.id,o.order_number,p.amount,p.method,p.status,p.paid_at,p.transaction_number FROM public.payment p JOIN public.repair_order o ON o.id=p.repair_order_id', 'o.order_number ILIKE %s OR p.transaction_number ILIKE %s', 'p.id DESC', [('pay','Принять оплату'),('refund','Возврат')]),
 'services': ('Услуги', OFFICE, 'SELECT id,name,category,base_price,duration_minutes,status FROM public.service', 'name ILIKE %s OR category ILIKE %s', 'id', [('new_service','Добавить услугу')]),
 'employees': ('Сотрудники', OFFICE, 'SELECT id,full_name,position,status,manager_id FROM public.employee', 'full_name ILIKE %s OR position ILIKE %s', 'id', [('new_employee','Добавить сотрудника'),('manager','Назначить руководителя'),('admission','Назначить допуск')]),
 'admissions': ('Допуски к услугам', OFFICE, 'SELECT es.employee_id,e.full_name,es.service_id,s.name,es.qualification FROM public.employee_service es JOIN public.employee e ON e.id=es.employee_id JOIN public.service s ON s.id=es.service_id', 'e.full_name ILIKE %s OR s.name ILIKE %s', 'es.employee_id,es.service_id', [('admission','Назначить допуск')]),
 'my_work': ('Мои работы', MECHANIC, 'SELECT repair_order_id,order_number,service_id,service_name,brand,model,license_plate,work_status,order_status FROM auto_security.v_my_work', 'order_number ILIKE %s OR service_name ILIKE %s', "CASE WHEN work_status='done' THEN 1 ELSE 0 END,repair_order_id DESC,service_id", [('my_work','Изменить статус работы')]),
 'debts': ('Задолженность', OFFICE, 'SELECT repair_order_id,order_number,status,total,paid,collectible_debt FROM public.v_order_payments WHERE collectible_debt>0', 'order_number ILIKE %s OR status ILIKE %s', 'collectible_debt DESC,repair_order_id', []),
 'low_stock': ('Критические остатки', OFFICE, 'SELECT spare_part_id,sku,name,stock_quantity,min_stock,shortage FROM public.v_low_stock_parts', 'sku ILIKE %s OR name ILIKE %s', 'stock_quantity,spare_part_id', []),
 'workload': ('Нагрузка сотрудников', OFFICE, 'SELECT employee_id,employee_name,position,upcoming_appointments,open_work_count,done_work_count,estimated_open_minutes FROM public.v_employee_workload', 'employee_name ILIKE %s OR position ILIKE %s', 'open_work_count DESC,employee_id', []),
 'revenue': ('Поступления по месяцам', OFFICE, "SELECT date_trunc('month',paid_at)::date AS month,SUM(amount) AS total,COUNT(*) AS payment_count FROM public.payment WHERE status='paid' GROUP BY 1", None, 'month DESC', []),
 'popular': ('Популярные услуги', OFFICE, "SELECT s.name,SUM(rs.quantity) AS quantity,SUM(rs.line_total) AS total FROM public.repair_order_service rs JOIN public.service s ON s.id=rs.service_id JOIN public.repair_order o ON o.id=rs.repair_order_id WHERE rs.status='done' AND o.status<>'cancelled' GROUP BY s.id,s.name", None, 'quantity DESC,name', []),
 'salaries': ('Зарплаты', ADMIN, 'SELECT id,full_name,position,salary FROM public.employee', 'full_name ILIKE %s OR position ILIKE %s', 'id', []),
}
LABELS = {'id':'ID','full_name':'ФИО','phone':'Телефон','email':'Email','address':'Адрес','client_name':'Клиент','client_id':'ID клиента','vehicle_id':'ID автомобиля','brand':'Марка','model':'Модель','vin':'VIN','license_plate':'Госномер','appointment_id':'ID записи','start_time':'Начало','end_time':'Окончание','status':'Статус','employee_name':'Сотрудник','employee_id':'ID сотрудника','reason':'Причина','order_number':'Номер заказа','created_at':'Создан','sku':'Артикул','name':'Название','unit':'Ед.','stock_quantity':'Остаток','min_stock':'Мин. остаток','unit_price':'Цена, ₽','amount':'Сумма, ₽','method':'Способ','paid_at':'Дата оплаты','transaction_number':'Транзакция','category':'Категория','base_price':'Цена, ₽','duration_minutes':'Минуты','position':'Должность','manager_id':'ID руководителя','service_id':'ID услуги','qualification':'Допуск','repair_order_id':'ID заказа','service_name':'Услуга','work_status':'Статус работы','order_status':'Статус заказа','total':'Стоимость, ₽','paid':'Оплачено, ₽','collectible_debt':'Долг, ₽','spare_part_id':'ID детали','shortage':'Дефицит','upcoming_appointments':'Будущие записи','open_work_count':'Открытые работы','done_work_count':'Выполнено','estimated_open_minutes':'Оценка, мин.','month':'Месяц','payment_count':'Платежи','quantity':'Количество','salary':'Зарплата, ₽','line_total':'Сумма, ₽','old_status':'Было','new_status':'Стало','changed_at':'Дата изменения','actual_end':'Завершён','service_names':'Услуги','problem':'Проблема','result':'Результат','mileage':'Пробег','planned_end':'Плановое завершение','services_total':'Работы, ₽','parts_total':'Запчасти, ₽','debt':'Расчётный долг, ₽'}
STATUS = {'created':'Создан','diagnostics':'Диагностика','in_progress':'В работе','waiting_parts':'Ожидание деталей','completed':'Завершён','issued':'Выдан','cancelled':'Отменён','pending':'Ожидает','confirmed':'Подтверждён','done':'Выполнена','paid':'Оплачен','refunded':'Возвращён','cash':'Наличные','card':'Карта','transfer':'Перевод','active':'Активен','inactive':'Неактивен','dismissed':'Уволен'}

def table(rows):
    from datetime import datetime
    from django.utils.timezone import localtime, is_aware
    cols = list(rows[0]) if rows else []
    def display(key,value):
        if value is None: return '—'
        if isinstance(value,datetime): return (localtime(value) if is_aware(value) else value).strftime('%d.%m.%Y %H:%M')
        if key in ('status','work_status','order_status','old_status','new_status','method'): return STATUS.get(value,value)
        return value
    return {'headers':[LABELS.get(c,c) for c in cols], 'rows':[{'values':[display(c,r[c]) for c in cols], 'data':r} for r in rows]}

def ctx(request, **kwargs):
    login = request.session.get('login')
    nav = [(key,val[0]) for key,val in PAGES.items() if login in val[1]]
    return {'login':login,'role_label':ACCOUNTS.get(login),'nav':nav,**kwargs}

def protected(roles=None):
    def deco(func):
        @wraps(func)
        def wrapper(request,*args,**kwargs):
            login=request.session.get('login')
            if login not in ACCOUNTS: return redirect('login')
            if roles is not None and login not in roles: return HttpResponseForbidden('Нет доступа к разделу.')
            try:
                # Проверка действующего сотрудника на каждом запросе.
                query(login,'SELECT public.current_employee_id() AS id')
                return func(request,*args,**kwargs)
            except psycopg.Error as exc:
                return render(request,'portal/error.html',ctx(request,title='Ошибка базы данных',error=exc.diag.message_primary or 'Не удалось подключиться к PostgreSQL.'),status=400)
        return wrapper
    return deco

@require_http_methods(['GET','POST'])
def login_view(request):
    if request.session.get('login') in ACCOUNTS: return redirect('home')
    form=LoginForm(request.POST if request.method=='POST' else None)
    if request.method=='POST' and form.is_valid():
        login=form.cleaned_data['login']; password=form.cleaned_data['password']
        if login in ACCOUNTS and constant_time_compare(password,password_for(login)):
            try:
                with connect(login) as conn:
                    conn.execute('SELECT public.current_employee_id()').fetchone()
                request.session.cycle_key(); rotate_token(request)
                request.session['login']=login
                return redirect('home')
            except psycopg.Error:
                form.add_error(None,'Не удалось войти в PostgreSQL. Проверьте настройку учётной записи.')
        else: form.add_error(None,'Неверный логин или пароль.')
    return render(request,'portal/login.html',{'form':form,'title':'Вход'})

@require_POST
def logout_view(request):
    request.session.flush(); rotate_token(request)
    return redirect('login')

@protected()
def home(request):
    login=request.session['login']
    if login in MECHANIC: return redirect('page',name='my_work')
    metrics=query(login,"""SELECT (SELECT count(*) FROM public.client) AS clients,
        (SELECT count(*) FROM public.v_active_repair_orders) AS orders,
        (SELECT count(*) FROM public.v_low_stock_parts) AS stock,
        (SELECT COALESCE(sum(collectible_debt),0) FROM public.v_order_payments) AS debt""")[0]
    return render(request,'portal/home.html',ctx(request,title='Главная',metrics=metrics))

@protected()
def page(request,name):
    if name not in PAGES: raise Http404
    title,roles,statement,search,order,actions=PAGES[name]
    login=request.session['login']
    if login not in roles: return HttpResponseForbidden('Нет доступа к разделу.')
    q=request.GET.get('q','').strip()[:100]
    try: number=max(1,min(100000,int(request.GET.get('page','1'))))
    except ValueError: number=1
    params=[]
    if search and q:
        statement += (' AND ' if ' WHERE ' in statement else ' WHERE ')+'('+search+')'
        params += ['%'+q+'%']*search.count('%s')
    selected_date = ''
    if name == 'appointments' and request.GET.get('date'):
        from datetime import date
        try:
            selected_date = date.fromisoformat(request.GET['date']).isoformat()
        except ValueError:
            selected_date = ''
        if selected_date:
            statement += (' AND ' if ' WHERE ' in statement else ' WHERE ')+'(start_time >= %s::date AND start_time < %s::date + interval \'1 day\')'
            params += [selected_date, selected_date]
    # Фиксированный размер страницы; %% в SQL нужен для psycopg.
    rows=query(login,statement+' ORDER BY '+order+' LIMIT %s OFFSET %s',(*params,51,(number-1)*50))
    return render(request,'portal/list.html',ctx(request,title=title,name=name,table=table(rows[:50]),q=q,search=bool(search),number=number,selected_date=selected_date,prev=number-1 if number>1 else None,next=number+1 if len(rows)>50 else None,actions=[a for a in actions if login in ACTIONS[a[0]][1]]))

@protected(OFFICE)
def order_detail(request,pk):
    login=request.session['login']
    orders=query(login,'SELECT id,order_number,status,client_id,vehicle_id,employee_id,created_at,planned_end,mileage,problem,result FROM public.repair_order WHERE id=%s',(pk,))
    if not orders: raise Http404
    totals=query(login,'SELECT total,paid,debt,collectible_debt FROM public.v_order_payments WHERE repair_order_id=%s',(pk,))[0]
    works=query(login,'SELECT rs.service_id,s.name,rs.employee_id,rs.quantity,rs.unit_price,rs.line_total,rs.status FROM public.repair_order_service rs JOIN public.service s ON s.id=rs.service_id WHERE rs.repair_order_id=%s ORDER BY rs.service_id',(pk,))
    parts=query(login,'SELECT rp.spare_part_id,p.name,rp.quantity,rp.unit_price,rp.line_total FROM public.repair_order_part rp JOIN public.spare_part p ON p.id=rp.spare_part_id WHERE rp.repair_order_id=%s ORDER BY rp.spare_part_id',(pk,))
    payments=query(login,'SELECT id,amount,method,status,paid_at FROM public.payment WHERE repair_order_id=%s ORDER BY id',(pk,))
    history=query(login,'SELECT old_status,new_status,employee_id,changed_at FROM public.order_status_history WHERE repair_order_id=%s ORDER BY changed_at,id',(pk,))
    actions=['order_status','cancel','add_service','add_part','part_quantity','remove_part','service_quantity','remove_service','assign','work_status','pay']
    return render(request,'portal/detail.html',ctx(request,title=orders[0]['order_number'],order=orders[0],totals=totals,sections=[('Заказ',table(orders)),('Работы',table(works)),('Запчасти',table(parts)),('Платежи',table(payments)),('История статусов',table(history))],actions=[(a,ACTIONS[a][0]) for a in actions]))

@protected(OFFICE)
def vehicle_history(request,pk):
    login=request.session['login']
    rows=query(login,'SELECT repair_order_id,order_number,actual_end,status,mileage,service_names,total FROM public.v_vehicle_service_history WHERE vehicle_id=%s ORDER BY actual_end DESC',(pk,))
    return render(request,'portal/detail.html',ctx(request,title=f'История автомобиля №{pk}',sections=[('Завершённые ремонты',table(rows))]))

@protected()
@require_http_methods(['GET','POST'])
def action(request,name):
    if name not in ACTIONS: raise Http404
    title,roles,statement,fields,dest=ACTIONS[name]
    login=request.session['login']
    if login not in roles: return HttpResponseForbidden('Нет доступа к операции.')
    initial={key:request.GET[key] for key in fields if key in request.GET}
    form=action_form(name,request.POST if request.method=='POST' else None,initial)
    if request.method=='POST' and form.is_valid():
        params=tuple(None if form.cleaned_data[k]=='' else form.cleaned_data[k] for k in fields)
        try:
            result=execute(login,statement,params)
        except psycopg.Error as exc:
            form.add_error(None,exc.diag.message_primary or 'Операция не выполнена.')
        else:
            messages.success(request,'Операция успешно выполнена.')
            if name=='order': return redirect('order_detail',pk=result['id'])
            if dest=='order_detail': return redirect('order_detail',pk=form.cleaned_data['order_id'])
            return redirect('page',name=dest)
    return render(request,'portal/form.html',ctx(request,title=title,form=form))
