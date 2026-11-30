import { useEffect, useState } from 'react';
import { Linking, Text, View } from 'react-native';
import { confirmAction, copyText } from '../lib/platform';
import { errorText, supabase } from '../lib/supabase';
import { buildWidgetScript, SCRIPTABLE_APP_STORE } from '../lib/widgetScript';
import { colors, spacing } from '../theme';
import { Button, Card, ErrorText, Muted, styles } from './ui';

const STEPS = [
  'Установите бесплатное приложение Scriptable из App Store.',
  'Нажмите «Скопировать скрипт» ниже.',
  'Откройте Scriptable → «+» → вставьте текст → вверху назовите «Remedy» → «Готово».',
  'Удерживайте палец на экране «Домой» → «+» (или «Изменить» → «Добавить виджет») → Scriptable → выберите размер → «Добавить».',
  'Нажмите на появившийся виджет → Script → Remedy. Так же — на экране блокировки.',
];

/** Карточка в настройках: виджет Remedy для экрана «Домой» и экрана блокировки iPhone. */
export default function WidgetCard() {
  const [token, setToken] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);
  const [resetting, setResetting] = useState(false);

  // Ключ получаем заранее: копирование в буфер на iPhone должно случиться сразу по нажатию.
  useEffect(() => {
    let alive = true;
    supabase.rpc('my_widget_token').then(({ data, error: e }) => {
      if (!alive) return;
      if (e) setError(errorText(e));
      else setToken(data as string);
    });
    return () => {
      alive = false;
    };
  }, []);

  const copy = async () => {
    if (!token) return;
    const ok = await copyText(buildWidgetScript(token));
    setCopied(ok);
    if (!ok) setError('Не получилось скопировать. Попробуйте ещё раз.');
    else setError(null);
  };

  const reset = () =>
    confirmAction('Сбросить ключ виджета?', 'Старый виджет перестанет обновляться — нужно будет скопировать скрипт заново.', 'Сбросить', async () => {
      setResetting(true);
      const { data, error: e } = await supabase.rpc('reset_widget_token');
      setResetting(false);
      if (e) setError(errorText(e));
      else {
        setToken(data as string);
        setCopied(false);
      }
    });

  return (
    <Card>
      <Text style={styles.body}>Котик, дни вместе и настроение партнёра — прямо на экране «Домой» и экране блокировки iPhone 📱</Text>
      <View style={{ gap: spacing.xs }}>
        {STEPS.map((s, i) => (
          <View key={i} style={{ flexDirection: 'row', gap: spacing.sm }}>
            <Text style={{ color: colors.primary, fontWeight: '800', width: 18 }}>{i + 1}.</Text>
            <Text style={[styles.muted, { flex: 1 }]}>{s}</Text>
          </View>
        ))}
      </View>
      <Button title="Открыть Scriptable в App Store" variant="secondary" onPress={() => Linking.openURL(SCRIPTABLE_APP_STORE)} />
      <Button title={copied ? 'Скопировано ✓' : 'Скопировать скрипт'} onPress={copy} disabled={!token} loading={!token && !error} />
      {copied ? <Muted>Теперь вставьте его в Scriptable (шаг 3).</Muted> : null}
      <ErrorText>{error}</ErrorText>
      <Muted>В скрипте ваш личный ключ: он открывает только данные для виджета. Если отправили его кому-то по ошибке — сбросьте.</Muted>
      <Button title="Сбросить ключ виджета" variant="ghost" onPress={reset} loading={resetting} disabled={!token} />
    </Card>
  );
}
