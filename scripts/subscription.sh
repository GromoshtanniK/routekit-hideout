# Общие настройки подписки для стадии 70 и выдачи ссылок клиентам.
SUB_DB=/etc/x-ui/x-ui.db

# panel_config проверяет домен, путь и порт до записи в SQLite.
configure_subscription() {
  sqlite3 -bail "$SUB_DB" <<SQL
.timeout 10000
BEGIN IMMEDIATE;
CREATE TEMP TABLE desired AS
  SELECT 'subCertFile' AS key, '$CERT' AS value
  UNION ALL SELECT 'subKeyFile', '$KEYF'
  UNION ALL SELECT 'subPort', '$SUB_PORT'
  UNION ALL SELECT 'subPath', '$SUB_PATH';
UPDATE settings SET value = (SELECT value FROM desired WHERE key = settings.key)
  WHERE key IN (SELECT key FROM desired)
    AND value IS NOT (SELECT value FROM desired WHERE key = settings.key);
INSERT INTO settings (key, value)
  SELECT key, value FROM desired WHERE NOT EXISTS
    (SELECT 1 FROM settings WHERE key = desired.key);
SELECT total_changes();
COMMIT;
SQL
}

subscription_url() {
  printf 'https://%s:%s%s%s\n' "$DOMAIN" "$SUB_PORT" "$SUB_PATH" "$1"
}
