import { type ComponentRef, useRef, useState } from 'react';
import { AppRegistry, Pressable, StyleSheet, Text, TextInput, View } from 'react-native';

function Input() {
  const [value, setValue] = useState('');
  const [events, setEvents] = useState<string[]>([]);
  const [height, setHeight] = useState(0);
  const notes = useRef<ComponentRef<typeof TextInput>>(null);
  const log = (entry: string) => setEvents((previous) => [...previous, entry]);

  return (
    <View style={styles.root}>
      <TextInput
        nativeID="upper"
        style={styles.field}
        value={value}
        onChangeText={(text) => {
          // A controlled input whose answer takes longer than a keystroke.
          const start = Date.now();
          while (Date.now() - start < 30) {}
          setValue(text.toUpperCase());
        }}
        onFocus={() => log('focus')}
        onBlur={() => log('blur')}
        onSubmitEditing={() => log('submit')}
        onKeyPress={(event) => log(`key:${event.nativeEvent.key}`)}
      />
      <TextInput
        ref={notes}
        nativeID="notes"
        multiline
        style={styles.notes}
        onContentSizeChange={(event) => setHeight(Math.round(event.nativeEvent.contentSize.height))}
      />
      <Pressable
        nativeID="focus-notes"
        style={styles.button}
        onPress={() => notes.current?.focus()}
      >
        <Text>Focus notes</Text>
      </Pressable>
      <Pressable nativeID="blur-notes" style={styles.button} onPress={() => notes.current?.blur()}>
        <Text>Blur notes</Text>
      </Pressable>
      <Text nativeID="value">{`value: ${value}`}</Text>
      <Text nativeID="events">{`events: ${events.join(',')}`}</Text>
      <Text nativeID="height">{`height: ${height}`}</Text>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, padding: 8, gap: 8 },
  field: { height: 32, borderWidth: 1, paddingHorizontal: 6, fontSize: 16 },
  notes: { minHeight: 32, borderWidth: 1, padding: 6, fontSize: 16 },
  button: { height: 32, width: 120, backgroundColor: '#3478f6' },
});

AppRegistry.registerComponent('Input', () => Input);
