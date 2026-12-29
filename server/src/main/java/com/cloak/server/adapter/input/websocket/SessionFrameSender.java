package com.cloak.server.adapter.input.websocket;

import java.io.IOException;
import java.util.UUID;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.handler.SessionLimitExceededException;

/**
 * Sends frames to the sessions {@link WebSocketSessionRegistry} returns, and closes a session on
 * any failure to send. The session's decorator lets one thread write the frames other threads
 * buffered, so a failure may belong to another frame than the one being sent, and that frame is
 * gone. It also ignores every frame after a limit is passed.
 *
 * <p>No delivery is lost by closing: the server keeps a message until its device confirms it or it
 * is 30 days old. The app reconnects by itself and fetches the backlog after every connect. A
 * receipt is not sent again: the app sends the message again with the same id until a receipt
 * comes, giving up after 5 failed tries or 24 hours. The server keeps one copy and answers
 * "accepted".
 *
 * <p>The decorator's {@code close} returns silently, closing nothing, while another thread holds
 * its close lock. On a failed write Tomcat closes the session itself, so that gap is narrow.
 */
@Component
public class SessionFrameSender {

  private static final Logger log = LoggerFactory.getLogger(SessionFrameSender.class);

  /**
   * Sends one frame. A failure is logged and never thrown, so it cannot stop the caller's other
   * work.
   *
   * @param session a session the registry returned
   * @param frame the frame to send
   * @param kind what the frame is, for the log
   * @param messageId the message the frame is about, for the log
   */
  public void send(WebSocketSession session, TextMessage frame, String kind, String messageId) {
    try {
      session.sendMessage(frame);
    } catch (IOException | RuntimeException e) {
      // The exception's class only: a send failure's message can name the session or its user.
      log.warn(
          "Session failed while sending {} for {}: {}",
          kind,
          loggable(messageId),
          e.getClass().getName());
      close(session, closeStatus(e), messageId);
    }
  }

  /**
   * Closes a session, after which nothing more is sent on it. A failure is logged and never thrown.
   *
   * @param session a session the registry returned
   * @param status why, for the client
   * @param messageId the message it is closed for, for the log
   */
  void close(WebSocketSession session, CloseStatus status, String messageId) {
    try {
      session.close(status);
    } catch (IOException | RuntimeException e) {
      log.warn("Session not closed, message {}: {}", loggable(messageId), e.getClass().getName());
    }
  }

  /**
   * A message id as it may be logged. A client chooses it, so anything but a UUID could forge log
   * lines or carry content.
   */
  static String loggable(String messageId) {
    if (messageId != null) {
      try {
        UUID.fromString(messageId);
        return messageId;
      } catch (IllegalArgumentException e) {
        // Fall through to the placeholder.
      }
    }
    return "(not a UUID)";
  }

  private static CloseStatus closeStatus(Exception failure) {
    if (failure instanceof SessionLimitExceededException limit
        && !CloseStatus.NO_STATUS_CODE.equals(limit.getStatus())) {
      return limit.getStatus();
    }
    return CloseStatus.SESSION_NOT_RELIABLE;
  }
}
