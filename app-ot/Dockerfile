FROM python:3.11-slim

WORKDIR /app

# 1. Устанавливаем ВСЕ зависимости (включая gunicorn) от имени root
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt gunicorn==21.2.0

# 2. Копируем код приложения
COPY app.py .

# 3. Создаем непривилегированного пользователя и назначаем права
RUN useradd -m -u 1000 appuser && chown -R appuser:appuser /app

# 4. Переключаемся на этого пользователя для безопасности
USER appuser

# 5. Запускаем приложение (gunicorn теперь гарантированно в /usr/local/bin, который есть в PATH)
CMD ["gunicorn", "--bind", "0.0.0.0:5000", "--workers", "2", "app:app"]
