import { Controller, Get } from '@nestjs/common';
import { Public } from './common/auth-context';

@Public()
@Controller('health')
export class HealthController {
  @Get()
  check(): { status: 'ok'; timestamp: string } {
    return { status: 'ok', timestamp: new Date().toISOString() };
  }
}
