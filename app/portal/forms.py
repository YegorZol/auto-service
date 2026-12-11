from django import forms
from django.utils import timezone
from .db import OFFICE, ADMIN, MECHANIC

class LoginForm(forms.Form):
    login = forms.CharField(label='Логин', max_length=63)
    password = forms.CharField(label='Пароль', widget=forms.PasswordInput, max_length=200)

def text(label, length=150, required=True):
    return forms.CharField(label=label,max_length=length,required=required)
def num(label, required=True, minimum=1):
    return forms.IntegerField(label=label,min_value=minimum,required=required)
def money(label, places=2):
    from decimal import Decimal
    return forms.DecimalField(label=label,max_digits=12,decimal_places=places,min_value=Decimal('0.001') if places==3 else Decimal('0.01'))
def choice(label, values):
    return forms.ChoiceField(label=label, choices=values)
def when(label, required=True):
    return forms.DateTimeField(label=label,required=required,widget=forms.DateTimeInput(attrs={'type':'datetime-local'},format='%Y-%m-%dT%H:%M'))

ORDER_STATES = [('diagnostics','Диагностика'),('in_progress','В работе'),('waiting_parts','Ожидание деталей'),('completed','Завершён'),('issued','Выдан')]
WORK_STATES = [('in_progress','В работе'),('done','Выполнена')]

# Название, допустимые роли, фиксированный SQL, поля в порядке параметров.
# Никакие имена функций или SQL-фрагменты не поступают от пользователя.
ACTIONS = {
 'client': ('Регистрация клиента', OFFICE, 'INSERT INTO public.client(full_name,phone,email,address) VALUES (%s,%s,%s,%s) RETURNING id', {'full_name':text('ФИО'), 'phone':text('Телефон',20), 'email':forms.EmailField(label='Email',required=False), 'address':text('Адрес',500,False)}, 'clients'),
 'vehicle': ('Регистрация автомобиля', OFFICE, 'INSERT INTO public.vehicle(client_id,brand,model,production_year,vin,license_plate,engine_type,engine_volume) VALUES (%s,%s,%s,%s,%s,%s,%s,%s) RETURNING id', {'client_id':num('ID клиента'), 'brand':text('Марка',60), 'model':text('Модель',60), 'production_year':forms.IntegerField(label='Год выпуска',min_value=1900,max_value=timezone.localdate().year), 'vin':text('VIN (17 символов)',17), 'license_plate':text('Госномер',20), 'engine_type':choice('Двигатель',[(x,x) for x in ('бензин','дизель','гибрид','электрический')]), 'engine_volume':forms.DecimalField(label='Объём двигателя, л',max_digits=4,decimal_places=2,min_value=0,required=False)}, 'vehicles'),
 'appointment': ('Запись на обслуживание', OFFICE, 'SELECT public.create_appointment(%s,%s,%s,%s,%s,%s) AS id', {'client_id':num('ID клиента'), 'vehicle_id':num('ID автомобиля'), 'employee_id':num('ID приёмщика'), 'start_time':when('Начало (Казань)'), 'end_time':when('Окончание (Казань)'), 'reason':text('Причина обращения',1000)}, 'appointments'),
 'appointment_status': ('Статус записи', OFFICE, 'SELECT public.set_appointment_status(%s,%s)', {'appointment_id':num('ID записи'), 'status':choice('Статус',[('confirmed','Подтверждена'),('completed','Завершена'),('cancelled','Отменена')])}, 'appointments'),
 'order': ('Создание заказ-наряда', OFFICE, 'SELECT public.create_repair_order(%s,%s,%s,%s,%s,%s,%s,%s) AS id', {'order_number':text('Номер заказа',30), 'client_id':num('ID клиента'), 'vehicle_id':num('ID автомобиля'), 'employee_id':num('ID ответственного'), 'mileage':num('Пробег, км',minimum=0), 'problem':text('Описание проблемы',1000), 'appointment_id':num('ID записи (необязательно)',False), 'planned_end':when('Плановое завершение',False)}, 'orders'),
 'add_service': ('Добавление услуги', OFFICE, 'SELECT public.add_service_to_order(%s,%s,%s,%s)', {'order_id':num('ID заказа'), 'service_id':num('ID услуги'), 'employee_id':num('ID исполнителя с допуском'), 'quantity':num('Количество')}, 'order_detail'),
 'add_part': ('Добавление запчасти', OFFICE, 'SELECT public.add_part_to_order(%s,%s,%s)', {'order_id':num('ID заказа'), 'part_id':num('ID запчасти'), 'quantity':money('Количество',3)}, 'order_detail'),
 'part_quantity': ('Количество запчастей', OFFICE, 'SELECT public.set_order_part_quantity(%s,%s,%s)', {'order_id':num('ID заказа'), 'part_id':num('ID запчасти'), 'quantity':money('Новое количество',3)}, 'order_detail'),
 'remove_part': ('Удаление запчасти', OFFICE, 'SELECT public.remove_part_from_order(%s,%s)', {'order_id':num('ID заказа'), 'part_id':num('ID запчасти')}, 'order_detail'),
 'service_quantity': ('Количество услуг', OFFICE, 'SELECT public.set_order_service_quantity(%s,%s,%s)', {'order_id':num('ID заказа'), 'service_id':num('ID услуги'), 'quantity':num('Новое количество')}, 'order_detail'),
 'remove_service': ('Удаление услуги', OFFICE, 'SELECT public.remove_service_from_order(%s,%s)', {'order_id':num('ID заказа'), 'service_id':num('ID услуги')}, 'order_detail'),
 'assign': ('Назначение исполнителя', OFFICE, 'SELECT public.assign_order_service_employee(%s,%s,%s)', {'order_id':num('ID заказа'), 'service_id':num('ID услуги'), 'employee_id':num('ID исполнителя')}, 'order_detail'),
 'order_status': ('Статус заказа', OFFICE, 'SELECT public.change_order_status(%s,%s,%s)', {'order_id':num('ID заказа'), 'status':choice('Новый статус',ORDER_STATES), 'result':text('Результат ремонта',1000,False)}, 'order_detail'),
 'cancel': ('Отмена заказа', OFFICE, 'SELECT public.cancel_order(%s)', {'order_id':num('ID заказа')}, 'order_detail'),
 'work_status': ('Статус работы', OFFICE, 'SELECT public.set_order_service_status(%s,%s,%s)', {'order_id':num('ID заказа'), 'service_id':num('ID услуги'), 'status':choice('Статус',WORK_STATES)}, 'order_detail'),
 'my_work': ('Статус моей работы', MECHANIC, 'SELECT auto_security.set_my_work_status(%s,%s,%s)', {'order_id':num('ID заказа'), 'service_id':num('ID услуги'), 'status':choice('Статус',WORK_STATES)}, 'my_work'),
 'pay': ('Регистрация платежа', OFFICE, 'SELECT public.register_payment(%s,%s,%s,%s) AS id', {'order_id':num('ID заказа'), 'amount':money('Сумма, ₽'), 'method':choice('Способ',[('cash','Наличные'),('card','Карта'),('transfer','Перевод')]), 'transaction_number':text('Номер транзакции',100,False)}, 'order_detail'),
 'refund': ('Возврат платежа', OFFICE, 'SELECT public.refund_payment(%s)', {'payment_id':num('ID платежа')}, 'payments'),
 'restock': ('Пополнение склада', ADMIN, 'SELECT auto_security.restock_part(%s,%s)', {'part_id':num('ID запчасти'), 'quantity':money('Количество',3)}, 'stock'),
 'new_service': ('Добавление услуги в справочник', ADMIN, 'INSERT INTO public.service(name,category,description,base_price,duration_minutes) VALUES (%s,%s,%s,%s,%s) RETURNING id', {'name':text('Название'), 'category':choice('Категория',[(x,x) for x in ('диагностика','техническое обслуживание','ремонт','шиномонтаж')]), 'description':text('Описание',1000,False), 'base_price':money('Цена, ₽'), 'duration_minutes':num('Длительность, мин.')}, 'services'),
 'admission': ('Допуск сотрудника к услуге', ADMIN, 'INSERT INTO public.employee_service(employee_id,service_id,qualification) VALUES (%s,%s,%s)', {'employee_id':num('ID исполнителя'), 'service_id':num('ID услуги'), 'qualification':text('Квалификация',50)}, 'employees'),
}

# Дополнительные административные операции со справочниками.
ACTIONS.update({
 'new_employee': ('Добавление сотрудника', ADMIN, 'INSERT INTO public.employee(full_name,position,phone,email,hire_date,salary) VALUES (%s,%s,%s,%s,%s,%s) RETURNING id', {'full_name':text('ФИО'), 'position':choice('Должность',[(x,x) for x in ('механик','диагност','мастер-приёмщик','администратор')]), 'phone':text('Телефон',20), 'email':forms.EmailField(label='Email'), 'hire_date':forms.DateField(label='Дата найма',widget=forms.DateInput(attrs={'type':'date'})), 'salary':money('Зарплата, ₽')}, 'employees'),
 'manager': ('Назначение руководителя', ADMIN, 'SELECT public.set_employee_manager(%s,%s)', {'employee_id':num('ID сотрудника'), 'manager_id':num('ID руководителя (пусто — без руководителя)',False)}, 'employees'),
 'new_part': ('Добавление запчасти', ADMIN, 'INSERT INTO public.spare_part(name,sku,manufacturer,category,unit_price,unit,min_stock) VALUES (%s,%s,%s,%s,%s,%s,%s) RETURNING id', {'name':text('Название'), 'sku':text('Артикул',50), 'manufacturer':text('Производитель',100), 'category':text('Категория',50), 'unit_price':money('Цена, ₽'), 'unit':choice('Единица',[(x,x) for x in ('шт.','л','кг','комплект')]), 'min_stock':forms.DecimalField(label='Минимальный остаток',max_digits=12,decimal_places=3,min_value=0)}, 'stock'),
})

def action_form(name, data=None, initial=None):
    fields = ACTIONS[name][3]
    cls = type('ActionForm', (forms.Form,), dict(fields))
    return cls(data=data, initial=initial)
