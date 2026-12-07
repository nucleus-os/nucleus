import { useEffect, useState } from 'react';
import { AppRegistry, Image, StyleSheet, Text, View } from 'react-native';

const swatch = require('./assets/swatch.png');
// A 3 by 5 pixel PNG.
const dot =
  'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAMAAAAFCAYAAACAcVaiAAAAEklEQVR4nGN4ZqPxH4YZyOAAAFjkIkj0kgRsAAAAAElFTkSuQmCC';

function Images() {
  const [events, setEvents] = useState<string[]>([]);
  const [size, setSize] = useState('');
  const [cached, setCached] = useState('');
  const log = (entry: string) => setEvents((previous) => [...previous, entry]);

  useEffect(() => {
    Image.getSize(dot).then(
      ({ width, height }) => setSize(`${width}x${height}`),
      () => setSize('error'),
    );
  }, []);

  return (
    <View style={styles.root}>
      <Image
        nativeID="bundled"
        source={swatch}
        style={styles.swatch}
        onLoad={(event) => {
          const { width, height } = event.nativeEvent.source;
          log(`bundled:${width}x${height}`);
        }}
      />
      <Image
        nativeID="data"
        source={{ uri: dot }}
        resizeMode="contain"
        style={styles.dot}
        onLoadStart={() => log('data:start')}
        onLoad={(event) => {
          const { width, height } = event.nativeEvent.source;
          log(`data:${width}x${height}`);
          Image.queryCache([dot]).then((result) => setCached(result[dot] ?? 'none'));
        }}
        onLoadEnd={() => log('data:end')}
      />
      <Image
        nativeID="missing"
        source={{ uri: 'file:///nonexistent/missing.png' }}
        style={styles.dot}
        onError={() => log('missing:error')}
        onLoadEnd={() => log('missing:end')}
      />
      <Text nativeID="events">{`events: ${events.join(',')}`}</Text>
      <Text nativeID="size">{`size: ${size}`}</Text>
      <Text nativeID="cached">{`cached: ${cached}`}</Text>
    </View>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, padding: 8, gap: 8 },
  swatch: { width: 4, height: 2 },
  dot: { width: 30, height: 50 },
});

AppRegistry.registerComponent('Images', () => Images);
