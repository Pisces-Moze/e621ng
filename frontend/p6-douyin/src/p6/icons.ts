// Register the icon sets used by the original components locally, so @iconify/vue
// never has to call https://api.iconify.design at runtime (the p6 page runs under
// the e621 CSP, which blocks that origin and leaves the icons blank).
import { addCollection } from '@iconify/vue'
import collections from './icons.json'

for (const collection of collections as any[]) {
  addCollection(collection)
}
