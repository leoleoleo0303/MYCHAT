import { createParamDecorator, ExecutionContext, SetMetadata } from '@nestjs/common';
import type { Request } from 'express';

export const PUBLIC_ROUTE_KEY = 'publicRoute';
export const Public = (): MethodDecorator & ClassDecorator =>
  SetMetadata(PUBLIC_ROUTE_KEY, true);

export interface AccessPrincipal {
  userId: string;
  deviceId: string;
  sessionId: string;
  accessTokenExpiresAt: number;
}

export interface AuthenticatedRequest extends Request {
  user: AccessPrincipal;
}

export const CurrentUser = createParamDecorator(
  (_data: unknown, context: ExecutionContext): AccessPrincipal => {
    const request = context.switchToHttp().getRequest<AuthenticatedRequest>();
    return request.user;
  },
);
