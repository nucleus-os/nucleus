import { useState } from 'react';
import { AppRegistry, Pressable, StyleSheet, Text, View } from 'react-native';

import { Greeting } from './Greeting';

function Counter() {
  const [count, setCount] = useState(0);
  return (
    <View style={styles.root}>
      <Greeting />
      <Pressable
        nativeID="increment"
        style={styles.button}
        onPress={() => setCount((value) => value + 1)}
      >
        <Text nativeID="count">{`count: ${count}`}</Text>
      </Pressable>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, padding: 16, gap: 8 },
  button: { width: 120, height: 40, backgroundColor: '#3478f6' },
});

AppRegistry.registerComponent('Counter', () => Counter);
