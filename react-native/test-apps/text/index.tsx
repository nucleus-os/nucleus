import { useState } from 'react';
import { AppRegistry, Text, View } from 'react-native';

const passage = 'The quick brown fox jumps over the lazy dog. '.repeat(6);

function TextApp() {
  const [pressed, setPressed] = useState('none');
  return (
    <View style={{ flex: 1, padding: 8, backgroundColor: '#ffffff' }}>
      <Text nativeID="mixed" style={{ fontSize: 16 }} onPress={() => setPressed('outer')}>
        Plain{' '}
        <Text
          style={{
            fontWeight: '700',
            color: '#ff0000',
            textDecorationLine: 'underline',
            letterSpacing: 2,
          }}
          onPress={() => setPressed('span')}
        >
          LINK
        </Text>
      </Text>
      <Text nativeID="clamped" numberOfLines={2} style={{ fontSize: 14 }}>
        {passage}
      </Text>
      <Text nativeID="unlimited" style={{ fontSize: 14 }}>
        {passage}
      </Text>
      <Text nativeID="selectable" selectable style={{ fontSize: 14 }}>
        Select me
      </Text>
      <Text nativeID="pressed">pressed: {pressed}</Text>
    </View>
  );
}

AppRegistry.registerComponent('Text', () => TextApp);
