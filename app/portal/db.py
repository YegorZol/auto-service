"""Каждый запрос выполняется под настоящим LOGIN PostgreSQL, не под postgres."""
import os
import psycopg
from psycopg.rows import dict_row

ACCOUNTS = {'auto_web_admin': 'Администратор', 'auto_web_reception': 'Мастер-приёмщик', 'auto_web_mechanic': 'Механик'}
OFFICE = ('auto_web_admin', 'auto_web_reception')
ADMIN = ('auto_web_admin',)
MECHANIC = ('auto_web_mechanic',)

def password_for(login):
    if login not in ACCOUNTS:
        raise ValueError('Неизвестная учётная запись')
    return os.environ[login.upper()+'_PASSWORD']

def connect(login):
    return psycopg.connect(host=os.environ['DB_HOST'], port=os.environ['DB_PORT'],
        dbname=os.environ['DB_NAME'], user=login, password=password_for(login),
        row_factory=dict_row, connect_timeout=5, options='-c timezone=Europe/Moscow')

def query(login, statement, params=()):
    with connect(login) as conn:
        return conn.execute(statement, params).fetchall()

def execute(login, statement, params=()):
    with connect(login) as conn:
        cur = conn.execute(statement, params)
        return cur.fetchone() if cur.description else None
