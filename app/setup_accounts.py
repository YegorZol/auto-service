"""Однократная локальная настройка трёх учебных учётных записей PostgreSQL."""
from pathlib import Path
from getpass import getpass
import secrets
import psycopg
from psycopg import sql

ROOT = Path(__file__).resolve().parents[1]
ENV = ROOT / '.env'
ACCOUNTS = [
    ('auto_web_admin', 'auto_admin', 'web-admin@example.test'),
    ('auto_web_reception', 'auto_receptionist', 'load-employee-41@example.test'),
    ('auto_web_mechanic', 'auto_mechanic', 'load-employee-1@example.test'),
]

def main():
    if ENV.exists():
        raise SystemExit('Файл .env уже существует. Настройка остановлена, ничего не перезаписано.')
    port = input('Порт PostgreSQL [5432]: ').strip() or '5432'
    port = int(port)
    password = getpass('Пароль postgres (не будет сохранён): ')
    values = {name: secrets.token_urlsafe(24) for name, _, _ in ACCOUNTS}
    created_file = False
    try:
        with psycopg.connect(host='127.0.0.1', port=port, dbname='auto_service', user='postgres', password=password, connect_timeout=5) as conn:
            with conn.cursor() as cur:
                for name, group, _ in ACCOUNTS:
                    cur.execute('SELECT 1 FROM pg_catalog.pg_roles WHERE rolname=%s', (name,))
                    if cur.fetchone():
                        raise RuntimeError(f'Роль {name} уже существует. Настройка остановлена.')
                    cur.execute('SELECT 1 FROM pg_catalog.pg_roles WHERE rolname=%s', (group,))
                    if not cur.fetchone():
                        raise RuntimeError(f'Нет групповой роли {group}. Сначала примените V005.')
                # Отдельный администратор: UNIQUE(employee_id) запрещает использовать
                # демо-администратора, уже связанного с postgres.
                cur.execute("""INSERT INTO public.employee(full_name,position,phone,email,hire_date,salary)
                    VALUES ('Учебный администратор приложения','администратор','+79000000199','web-admin@example.test',CURRENT_DATE,90000)""")
                for name, group, email in ACCOUNTS:
                    cur.execute('SELECT id FROM public.employee WHERE email=%s AND status=\'active\'', (email,))
                    employee = cur.fetchone()
                    if not employee:
                        raise RuntimeError(f'Не найден действующий сотрудник {email}.')
                    cur.execute(sql.SQL('CREATE ROLE {} LOGIN INHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD {}').format(sql.Identifier(name),sql.Literal(values[name])))
                    cur.execute(sql.SQL('GRANT {} TO {}').format(sql.Identifier(group),sql.Identifier(name)))
                    cur.execute('INSERT INTO auto_security.employee_login(login_name,employee_id) VALUES (%s,%s)', (name, employee[0]))
            lines = ['DB_HOST=127.0.0.1', f'DB_PORT={port}', 'DB_NAME=auto_service', 'DJANGO_SECRET_KEY='+secrets.token_urlsafe(64)]
            lines += [name.upper()+'_PASSWORD='+values[name] for name,_,_ in ACCOUNTS]
            with ENV.open('x',encoding='utf-8') as f:
                created_file = True
                f.write('\n'.join(lines)+'\n')
    except BaseException:
        if created_file:
            ENV.unlink(missing_ok=True)
        raise
    print('Готово: три LOGIN-роли созданы, .env сохранён локально. Откройте .env для получения паролей.')

if __name__ == '__main__':
    main()
