import { randomBytes, scrypt, timingSafeEqual } from 'node:crypto';

const KEY_LENGTH = 64;
const FORMAT = 'scrypt-v1';

function derive(password: string, salt: Buffer): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    scrypt(password, salt, KEY_LENGTH, (error, key) => {
      if (error) {
        reject(error);
        return;
      }
      resolve(key);
    });
  });
}

export async function hashPassword(password: string): Promise<string> {
  const salt = randomBytes(16);
  const key = await derive(password, salt);
  return `${FORMAT}$${salt.toString('base64')}$${key.toString('base64')}`;
}

export async function verifyPassword(
  password: string,
  encoded: string,
): Promise<boolean> {
  const [format, saltText, keyText, extra] = encoded.split('$');
  if (format !== FORMAT || !saltText || !keyText || extra !== undefined) {
    return false;
  }

  try {
    const salt = Buffer.from(saltText, 'base64');
    const expected = Buffer.from(keyText, 'base64');
    if (salt.toString('base64') !== saltText || expected.length !== KEY_LENGTH) {
      return false;
    }
    const actual = await derive(password, salt);
    return timingSafeEqual(actual, expected);
  } catch {
    return false;
  }
}
