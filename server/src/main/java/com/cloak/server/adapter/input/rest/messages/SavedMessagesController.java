package com.cloak.server.adapter.input.rest.messages;

import com.cloak.server.usecase.ConfirmSavedMessagesUseCase;
import org.springframework.http.ResponseEntity;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RestController;

/**
 * Where a device says which messages it has saved, so that the server deletes its copies. The user
 * is always the authenticated JWT {@code sub}, so nobody can delete another user's messages.
 */
@RestController
public class SavedMessagesController {

  private final ConfirmSavedMessagesUseCase useCase;

  SavedMessagesController(ConfirmSavedMessagesUseCase useCase) {
    this.useCase = useCase;
  }

  /**
   * Deletes the listed messages that are addressed to the caller's device.
   *
   * @param jwt the validated Keycloak JWT (recipient {@code sub} extracted server-side)
   * @param request the device and the messages it has saved
   * @return 204, whether or not there was anything to delete; 400 for a malformed request
   */
  @PostMapping("/v1/messages/saved")
  ResponseEntity<Void> saved(
      @AuthenticationPrincipal Jwt jwt, @RequestBody SavedMessagesRequest request) {
    useCase.confirm(jwt.getSubject(), request.device(), request.ids());
    return ResponseEntity.noContent().build();
  }
}
