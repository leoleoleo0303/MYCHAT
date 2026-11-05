import {
  Body,
  Controller,
  Delete,
  Get,
  HttpCode,
  Param,
  ParseUUIDPipe,
  Patch,
  Post,
  Query,
} from '@nestjs/common';
import { CurrentUser, type AccessPrincipal } from '../common/auth-context';
import {
  AddCircleMemberDto,
  CreateCircleCommentDto,
  CreateCircleDto,
  CreateCirclePostDto,
  CursorPageQueryDto,
  JoinCircleDto,
  RespondJoinRequestDto,
  SearchCirclesQueryDto,
  UpdateCircleDto,
  UpdateCircleMemberRoleDto,
} from './circles.dto';
import { CirclesService } from './circles.service';

const uuid = new ParseUUIDPipe({ version: '4' });

@Controller('circles')
export class CirclesController {
  constructor(private readonly circles: CirclesService) {}

  @Post()
  create(
    @CurrentUser() principal: AccessPrincipal,
    @Body() dto: CreateCircleDto,
  ): Promise<object> {
    return this.circles.create(principal.userId, dto);
  }

  @Get('search')
  search(
    @CurrentUser() principal: AccessPrincipal,
    @Query() query: SearchCirclesQueryDto,
  ): Promise<object[]> {
    return this.circles.search(principal.userId, query.q || undefined);
  }

  @Get('mine')
  mine(@CurrentUser() principal: AccessPrincipal): Promise<object[]> {
    return this.circles.mine(principal.userId);
  }

  @Get(':circleId')
  get(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
  ): Promise<object> {
    return this.circles.get(principal.userId, circleId);
  }

  @Patch(':circleId')
  update(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Body() dto: UpdateCircleDto,
  ): Promise<object> {
    return this.circles.update(principal.userId, circleId, dto);
  }

  @Delete(':circleId')
  @HttpCode(204)
  dissolve(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
  ): Promise<void> {
    return this.circles.dissolve(principal.userId, circleId);
  }

  @Post(':circleId/join')
  join(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Body() dto: JoinCircleDto,
  ): Promise<object> {
    return this.circles.join(principal.userId, circleId, dto);
  }

  @Post(':circleId/leave')
  @HttpCode(204)
  leave(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
  ): Promise<void> {
    return this.circles.leave(principal.userId, circleId);
  }

  @Get(':circleId/members')
  members(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
  ): Promise<object[]> {
    return this.circles.listMembers(principal.userId, circleId);
  }

  @Post(':circleId/members')
  @HttpCode(204)
  addMember(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Body() dto: AddCircleMemberDto,
  ): Promise<void> {
    return this.circles.addMember(principal.userId, circleId, dto.userId);
  }

  @Delete(':circleId/members/:userId')
  @HttpCode(204)
  removeMember(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Param('userId', uuid) userId: string,
  ): Promise<void> {
    return this.circles.removeMember(principal.userId, circleId, userId);
  }

  @Patch(':circleId/members/:userId')
  @HttpCode(204)
  setRole(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Param('userId', uuid) userId: string,
    @Body() dto: UpdateCircleMemberRoleDto,
  ): Promise<void> {
    return this.circles.setRole(principal.userId, circleId, userId, dto.role);
  }

  @Get(':circleId/requests')
  requests(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
  ): Promise<object[]> {
    return this.circles.listRequests(principal.userId, circleId);
  }

  @Post(':circleId/requests/:requestId')
  @HttpCode(204)
  respond(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Param('requestId', uuid) requestId: string,
    @Body() dto: RespondJoinRequestDto,
  ): Promise<void> {
    return this.circles.respond(principal.userId, circleId, requestId, dto.approve);
  }

  @Get(':circleId/posts')
  posts(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Query() query: CursorPageQueryDto,
  ): Promise<{ items: object[]; nextCursor: string | null }> {
    return this.circles.listPosts(principal.userId, circleId, query);
  }

  @Post(':circleId/posts')
  createPost(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Body() dto: CreateCirclePostDto,
  ): Promise<object> {
    return this.circles.createPost(principal.userId, circleId, dto);
  }

  @Delete(':circleId/posts/:postId')
  @HttpCode(204)
  deletePost(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Param('postId', uuid) postId: string,
  ): Promise<void> {
    return this.circles.deletePost(principal.userId, circleId, postId);
  }

  @Get(':circleId/posts/:postId/comments')
  comments(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Param('postId', uuid) postId: string,
    @Query() query: CursorPageQueryDto,
  ): Promise<{ items: object[]; nextCursor: string | null }> {
    return this.circles.listComments(principal.userId, circleId, postId, query);
  }

  @Post(':circleId/posts/:postId/comments')
  createComment(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Param('postId', uuid) postId: string,
    @Body() dto: CreateCircleCommentDto,
  ): Promise<object> {
    return this.circles.createComment(principal.userId, circleId, postId, dto);
  }

  @Delete(':circleId/posts/:postId/comments/:commentId')
  @HttpCode(204)
  deleteComment(
    @CurrentUser() principal: AccessPrincipal,
    @Param('circleId', uuid) circleId: string,
    @Param('postId', uuid) postId: string,
    @Param('commentId', uuid) commentId: string,
  ): Promise<void> {
    return this.circles.deleteComment(principal.userId, circleId, postId, commentId);
  }
}
