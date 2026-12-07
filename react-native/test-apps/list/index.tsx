import { useRef, useState } from 'react';
import { AppRegistry, FlatList, Pressable, StyleSheet, Text, View } from 'react-native';

const rows = Array.from({ length: 1000 }, (_, index) => index);
const rowHeight = 40;

function List() {
  const list = useRef<FlatList<number>>(null);
  const [pressed, setPressed] = useState('none');
  return (
    <View style={styles.root}>
      <View style={styles.header}>
        <Pressable
          nativeID="jump"
          style={styles.jump}
          onPress={() => list.current?.scrollToIndex({ index: 900, animated: false })}
        >
          <Text>Jump</Text>
        </Pressable>
        <Text nativeID="pressed">{`pressed: ${pressed}`}</Text>
      </View>
      <FlatList
        ref={list}
        nativeID="list"
        style={styles.list}
        data={rows}
        keyExtractor={(row) => String(row)}
        getItemLayout={(_, index) => ({ length: rowHeight, offset: rowHeight * index, index })}
        renderItem={({ item }) => (
          <Pressable
            nativeID={`row-${item}`}
            style={styles.row}
            onPress={() => setPressed(String(item))}
          >
            <Text>{`Row ${item}`}</Text>
          </Pressable>
        )}
      />
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1 },
  header: { height: 40, flexDirection: 'row', alignItems: 'center', gap: 8 },
  jump: { width: 80, height: 32, backgroundColor: '#3478f6' },
  list: { flex: 1 },
  row: { height: rowHeight, justifyContent: 'center', paddingHorizontal: 8 },
});

AppRegistry.registerComponent('List', () => List);
