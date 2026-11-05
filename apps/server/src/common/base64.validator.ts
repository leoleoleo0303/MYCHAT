import {
  registerDecorator,
  type ValidationArguments,
  type ValidationOptions,
} from 'class-validator';

interface Base64ByteOptions {
  exactBytes?: number;
  minBytes?: number;
  maxBytes?: number;
}

const CANONICAL_BASE64 =
  /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;

function isCanonicalBase64(value: unknown, options: Base64ByteOptions): boolean {
  if (typeof value !== 'string' || !value || !CANONICAL_BASE64.test(value)) {
    return false;
  }
  const bytes = Buffer.from(value, 'base64');
  if (bytes.toString('base64') !== value) {
    return false;
  }
  if (options.exactBytes !== undefined && bytes.length !== options.exactBytes) {
    return false;
  }
  if (options.minBytes !== undefined && bytes.length < options.minBytes) {
    return false;
  }
  if (options.maxBytes !== undefined && bytes.length > options.maxBytes) {
    return false;
  }
  return true;
}

export function IsCanonicalBase64(
  options: Base64ByteOptions,
  validationOptions?: ValidationOptions,
): PropertyDecorator {
  return (target: object, propertyName: string | symbol): void => {
    registerDecorator({
      name: 'isCanonicalBase64',
      target: target.constructor,
      propertyName: String(propertyName),
      constraints: [options],
      options: validationOptions,
      validator: {
        validate(value: unknown): boolean {
          return isCanonicalBase64(value, options);
        },
        defaultMessage(arguments_: ValidationArguments): string {
          return `${arguments_.property} must be canonical base64 with the required byte length`;
        },
      },
    });
  };
}
