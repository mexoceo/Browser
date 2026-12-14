import sharp from 'sharp';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const here = path.dirname(fileURLToPath(import.meta.url));
const svg = path.join(here, '..', 'build', 'icon.svg');
const png = path.join(here, '..', 'build', 'icon.png');

await sharp(svg).resize(1024, 1024).png().toFile(png);
console.log('Mexo Browser icon written to', png);
