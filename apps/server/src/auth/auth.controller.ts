import { Body, Controller, HttpCode, HttpStatus, Post } from '@nestjs/common';
import { CurrentUser, Public, type AccessPrincipal } from '../common/auth-context';
import { AuthService, type AuthResult } from './auth.service';
import { LoginDto, RefreshDto, RegisterDto, VerifyPasswordDto } from './auth.dto';

@Controller('auth')
export class AuthController {
  constructor(private readonly authService: AuthService) {}

  @Public()
  @Post('register')
  register(@Body() dto: RegisterDto): Promise<AuthResult> {
    return this.authService.register(dto);
  }

  @Public()
  @HttpCode(HttpStatus.OK)
  @Post('login')
  login(@Body() dto: LoginDto): Promise<AuthResult> {
    return this.authService.login(dto);
  }

  @Public()
  @HttpCode(HttpStatus.OK)
  @Post('refresh')
  refresh(@Body() dto: RefreshDto): Promise<AuthResult> {
    return this.authService.refresh(dto.refreshToken);
  }

  @HttpCode(HttpStatus.NO_CONTENT)
  @Post('verify-password')
  async verifyPassword(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: VerifyPasswordDto,
  ): Promise<void> {
    await this.authService.verifyPassword(principal, dto.password);
  }

  @HttpCode(HttpStatus.NO_CONTENT)
  @Post('logout')
  async logout(@CurrentUser() principal: AccessPrincipal): Promise<void> {
    await this.authService.logout(principal);
  }
}
