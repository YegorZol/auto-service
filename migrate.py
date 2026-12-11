"""Запуск SQL-миграций PostgreSQL через psql (без сторонних библиотек)."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
INITIAL = [
    'V001__schema.sql', 'V002__logic.sql', 'V003__views.sql',
    'V004__indexes.sql', 'V005__roles.sql',
]
TABLES = ('appointment client employee employee_service order_status_history '
          'payment repair_order repair_order_part repair_order_service service '
          'spare_part vehicle').split()
VIEWS = ('v_active_repair_orders v_appointment_schedule v_client_vehicles '
         'v_employee_workload v_low_stock_parts v_order_payments v_order_total '
         'v_vehicle_service_history').split()
FUNCTIONS = ('calculate_order_total calculate_order_paid calculate_order_debt '
             'create_appointment register_payment create_repair_order '
             'lock_editable_order add_service_to_order update_spare_part_stock '
             'add_part_to_order set_order_part_quantity remove_part_from_order '
             'current_employee_id validate_order_status record_order_status_history '
             'change_order_status set_order_service_status cancel_order refund_payment '
             'set_order_service_quantity remove_service_from_order '
             'assign_order_service_employee set_appointment_status set_employee_manager').split()
INDEXES = ('idx_repair_order_vehicle_created idx_appointment_employee_start '
           'idx_payment_order_status').split()


def sql_list(items):
    return ', '.join("'" + x.replace("'", "''") + "'" for x in items)


def read_migrations():
    """Проверяем имена, порядок, хеши и снимаем внешние BEGIN/COMMIT."""
    result = []
    seen = set()
    for path in sorted((ROOT / 'migrations').glob('V*.sql')):
        match = re.fullmatch(r'V([0-9]{3})__[a-zA-Z0-9_]+\.sql', path.name)
        if not match:
            raise ValueError(f'Некорректное имя миграции: {path.name}')
        version = int(match.group(1))
        if version in seen or version == 0:
            raise ValueError(f'Повтор или недопустимый номер: {path.name}')
        seen.add(version)
        source = path.read_text(encoding='utf-8-sig')  # нормализует CRLF/LF
        checksum = hashlib.sha256(source.encode('utf-8')).hexdigest()
        lines = source.splitlines()
        # В наших пяти файлах по одному внешнему BEGIN; и COMMIT;.
        # psql --single-transaction сам оборачивает весь запуск в транзакцию.
        begins = [i for i, line in enumerate(lines) if line.strip().upper() == 'BEGIN;']
        commits = [i for i, line in enumerate(lines) if line.strip().upper() == 'COMMIT;']
        if len(begins) != 1 or len(commits) != 1 or begins[0] >= commits[0]:
            raise ValueError(f'Ожидается одна внешняя пара BEGIN/COMMIT: {path.name}')
        if any(s.strip() and not s.lstrip().startswith('--') for s in lines[commits[0]+1:]):
            raise ValueError(f'Команды после COMMIT: {path.name}')
        body = '\n'.join(line for i, line in enumerate(lines) if i not in (begins[0], commits[0]))
        # Скрипты проекта — обычный SQL, без дополнительных команд psql.
        if re.search(r'^\s*\\', body, re.M):
            raise ValueError(f'Команды psql внутри миграции запрещены: {path.name}')
        result.append((version, path.name, checksum, body))
    if [m[1] for m in result[:5]] != INITIAL:
        raise ValueError('Не найдены все пять исходных миграций в правильном порядке')
    if [m[0] for m in result] != list(range(1, len(result)+1)):
        raise ValueError('Номера миграций должны идти подряд, начиная с V001')
    if not all(re.search(r'\bFUNCTION\s+public\.' + name + r'\s*\(', result[1][3], re.I)
               for name in FUNCTIONS):
        raise ValueError('V002 неполная: нужна последняя версия с 24 функциями и 3 триггерами')
    return result


def baseline_checks():
    """Контроль наличия основных объектов перед регистрацией ручной установки."""
    return f'''
DO $check$
BEGIN
    IF (SELECT count(*) FROM information_schema.tables
        WHERE table_schema='public' AND table_type='BASE TABLE'
          AND table_name IN ({sql_list(TABLES)})) <> 12
       OR (SELECT count(*) FROM pg_catalog.pg_constraint
           WHERE connamespace='public'::regnamespace) <> 176
       OR (SELECT count(DISTINCT proname) FROM pg_catalog.pg_proc
           WHERE pronamespace='public'::regnamespace
             AND proname IN ({sql_list(FUNCTIONS)})) <> 24
       OR (SELECT count(*) FROM information_schema.views
           WHERE table_schema='public' AND table_name IN ({sql_list(VIEWS)})) <> 8
       OR (SELECT count(*) FROM pg_catalog.pg_trigger t
           JOIN pg_catalog.pg_class c ON c.oid=t.tgrelid
           JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
           WHERE n.nspname='public' AND NOT t.tgisinternal AND t.tgenabled IN ('O','A')
             AND ((c.relname='repair_order' AND t.tgname IN
                  ('trg_order_status_history','trg_validate_order_status'))
               OR (c.relname='repair_order_part' AND t.tgname='trg_update_spare_part_stock'))) <> 3
       OR (SELECT count(*) FROM pg_catalog.pg_indexes
           WHERE schemaname='public' AND indexname IN ({sql_list(INDEXES)})) <> 3
       OR (SELECT count(*) FROM pg_catalog.pg_roles
           WHERE rolname IN ('auto_admin','auto_receptionist','auto_mechanic')
             AND NOT (rolcanlogin OR rolsuper OR rolcreatedb OR rolcreaterole OR rolbypassrls)) <> 3
       OR to_regclass('auto_security.employee_login') IS NULL
       OR to_regclass('auto_security.v_my_work') IS NULL
       OR to_regprocedure('auto_security.set_my_work_status(bigint,bigint,text)') IS NULL
       OR to_regprocedure('auto_security.restock_part(bigint,numeric)') IS NULL
    THEN
        RAISE EXCEPTION 'Baseline refused: database objects do not match V001-V005';
    END IF;
    IF NOT has_table_privilege('auto_mechanic','auto_security.v_my_work','SELECT')
       OR has_column_privilege('auto_mechanic','public.employee','salary','SELECT') THEN
        RAISE EXCEPTION 'Baseline refused: mechanic privileges do not match V005';
    END IF;
END;
$check$;
'''


def build_script(migrations, baseline):
    values = ',\n'.join(f"({v}, '{name}', '{sha}')" for v, name, sha, _ in migrations)
    script = [r'\set ON_ERROR_STOP on', '''
-- Один запуск мигратора за раз в данной БД.
SELECT pg_catalog.pg_advisory_xact_lock(827341, 1);
CREATE SCHEMA IF NOT EXISTS auto_migrations;
REVOKE ALL ON SCHEMA auto_migrations FROM PUBLIC;
CREATE TABLE IF NOT EXISTS auto_migrations.schema_migrations (
    version integer PRIMARY KEY,
    filename text NOT NULL UNIQUE,
    checksum text NOT NULL CHECK (length(checksum)=64),
    applied_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    method text NOT NULL CHECK (method IN ('applied','baseline'))
);
REVOKE ALL ON auto_migrations.schema_migrations FROM PUBLIC;
CREATE TEMP TABLE expected_migrations (
    version integer PRIMARY KEY, filename text NOT NULL, checksum text NOT NULL
) ON COMMIT DROP;
''', 'INSERT INTO pg_temp.expected_migrations VALUES\n' + values + ';', '''
-- Запрещаем незаметно менять уже зарегистрированные миграции или порядок.
DO $check$
BEGIN
    IF EXISTS (SELECT 1 FROM auto_migrations.schema_migrations a
        LEFT JOIN pg_temp.expected_migrations e USING (version)
        WHERE e.version IS NULL OR a.filename<>e.filename OR a.checksum<>e.checksum)
    THEN RAISE EXCEPTION 'Migration history differs from local SQL files'; END IF;
    IF EXISTS (SELECT 1 FROM pg_temp.expected_migrations e
        WHERE e.version < (SELECT max(version) FROM auto_migrations.schema_migrations)
          AND NOT EXISTS (SELECT 1 FROM auto_migrations.schema_migrations a WHERE a.version=e.version))
    THEN RAISE EXCEPTION 'Migration history contains a gap'; END IF;
END;
$check$;
''']
    if baseline:
        script.extend(['''
DO $check$
BEGIN
    IF EXISTS (SELECT 1 FROM auto_migrations.schema_migrations) THEN
        RAISE EXCEPTION 'Baseline is only allowed with an empty migration journal';
    END IF;
END;
$check$;
''', baseline_checks(), '''
INSERT INTO auto_migrations.schema_migrations(version,filename,checksum,method)
SELECT version,filename,checksum,'baseline' FROM pg_temp.expected_migrations
WHERE version <= 5 ORDER BY version;
''', r'\echo Baseline V001-V005 registered; SQL migrations were not replayed.'])
    else:
        script.append(f'''
DO $check$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM auto_migrations.schema_migrations)
       AND (EXISTS (SELECT 1 FROM information_schema.tables
                    WHERE table_schema='public' AND table_name IN ({sql_list(TABLES)}))
            OR to_regnamespace('auto_security') IS NOT NULL)
    THEN RAISE EXCEPTION 'Existing unregistered database; review and use --baseline if appropriate'; END IF;
END;
$check$;
''')
        for version, filename, checksum, body in migrations:
            script.extend([
                f'SELECT NOT EXISTS (SELECT 1 FROM auto_migrations.schema_migrations WHERE version={version}) AS pending \\gset',
                r'\if :pending',
                f'\\echo Applying {filename}',
                # Восстанавливаем стандартный search_path между миграциями.
                'SET LOCAL search_path TO public;', body,
                f"INSERT INTO auto_migrations.schema_migrations(version,filename,checksum,method) VALUES ({version},'{filename}','{checksum}','applied');",
                r'\else', f'\\echo Skipping {filename} (already registered)', r'\endif',
            ])
    script.append('SELECT version, filename, method, applied_at FROM auto_migrations.schema_migrations ORDER BY version;')
    return '\n'.join(script) + '\n'


def find_psql(explicit):
    if explicit:
        return explicit
    found = shutil.which('psql')
    if found:
        return found
    candidate = Path(os.environ.get('ProgramFiles', r'C:\Program Files')) / 'PostgreSQL' / '18' / 'bin' / 'psql.exe'
    if candidate.is_file():
        return str(candidate)
    raise ValueError('psql не найден: укажите --psql "C:\\...\\psql.exe"')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--database', required=True, help='Имя уже созданной базы данных')
    parser.add_argument('--host', default='localhost')
    parser.add_argument('--port', default='5432')
    parser.add_argument('--user', default='postgres')
    parser.add_argument('--psql', help='Путь к psql.exe, если не найден автоматически')
    parser.add_argument('--baseline', action='store_true', help='Зарегистрировать проверенные V001–V005 без запуска SQL')
    args = parser.parse_args()
    try:
        migrations = read_migrations()
        psql = find_psql(args.psql)
        script = build_script(migrations, args.baseline)
        # Временный файл, чтобы psql мог запрашивать пароль с клавиатуры.
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / 'run.sql'
            path.write_text(script, encoding='utf-8', newline='\n')
            command = [psql, '-X', '-v', 'ON_ERROR_STOP=1', '--single-transaction',
                       '-h', args.host, '-p', args.port, '-U', args.user,
                       '-d', args.database, '-f', str(path)]
            env = dict(os.environ, PGCLIENTENCODING='UTF8')
            completed = subprocess.run(command, env=env, check=False)
        if completed.returncode:
            print('Миграция не завершена. Транзакция не зафиксирована.')
            return completed.returncode
        print('Успешно: журнал миграций зафиксирован.')
        return 0
    except (OSError, ValueError) as error:
        print(f'Ошибка: {error}')
        return 1


if __name__ == '__main__':
    raise SystemExit(main())
