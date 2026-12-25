package com.cloak.server.adapter.input.websocket;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.handler.ConcurrentWebSocketSessionDecorator;

class WebSocketSessionRegistryTest {

  private final WebSocketSessionRegistry registry = new WebSocketSessionRegistry();
  private final SessionFrameSender sender = new SessionFrameSender();

  @Test
  void addedSession_isReturnedForItsSubAndId() {
    WebSocketSession added = registry.add("bob-sub", session("s1"));

    assertThat(added.getId()).isEqualTo("s1");
    assertThat(registry.sessionsFor("bob-sub")).containsExactly(added);
    assertThat(registry.find("bob-sub", "s1")).containsSame(added);
    assertThat(registry.find("alice-sub", "s1")).isEmpty();
    assertThat(registry.find("bob-sub", "s2")).isEmpty();
  }

  // Without them one slow client would hold its senders, and their buffered frames, without bound.
  @Test
  void addedSession_isLimitedInSendTimeAndBuffer() {
    WebSocketSession added = registry.add("bob-sub", session("s1"));

    assertThat(added)
        .isInstanceOfSatisfying(
            ConcurrentWebSocketSessionDecorator.class,
            limited -> {
              assertThat(limited.getSendTimeLimit()).isEqualTo(10_000);
              assertThat(limited.getBufferSizeLimit()).isEqualTo(512 * 1024);
            });
  }

  @Test
  void unknownSub_returnsEmptySet() {
    assertThat(registry.sessionsFor("nobody")).isEmpty();
  }

  @Test
  void removedByOriginalSession_isGone() {
    WebSocketSession a = session("a");
    registry.add("bob-sub", a);
    WebSocketSession b = registry.add("bob-sub", session("b"));

    registry.remove("bob-sub", a);

    assertThat(registry.sessionsFor("bob-sub")).containsExactly(b);
    assertThat(registry.find("bob-sub", "a")).isEmpty();
  }

  @Test
  void removingLastSession_clearsTheSub_andReAddWorks() {
    WebSocketSession a = session("a");
    registry.add("bob-sub", a);
    registry.remove("bob-sub", a);
    assertThat(registry.sessionsFor("bob-sub")).isEmpty();

    // The sub's entry was dropped (no empty-set leak); a fresh connection still registers cleanly.
    WebSocketSession b = registry.add("bob-sub", session("b"));
    assertThat(registry.sessionsFor("bob-sub")).containsExactly(b);
  }

  @Test
  @Tag("spec:messaging/receipt-and-delivery-at-the-same-time")
  void twoThreadsSending_bothFramesArrive() throws Exception {
    var arrived = new CopyOnWriteArrayList<String>();
    var writing = new AtomicBoolean();
    var firstIsWriting = new CountDownLatch(1);
    var release = new CountDownLatch(1);
    WebSocketSession tomcatLike = session("s1");
    // Tomcat refuses a write while another thread's write is under way.
    doAnswer(
            call -> {
              if (!writing.compareAndSet(false, true)) {
                throw new IllegalStateException("TEXT_FULL_WRITING");
              }
              firstIsWriting.countDown();
              release.await(10, TimeUnit.SECONDS);
              arrived.add(call.<TextMessage>getArgument(0).getPayload());
              writing.set(false);
              return null;
            })
        .when(tomcatLike)
        .sendMessage(any());
    WebSocketSession registered = registry.add("bob-sub", tomcatLike);

    var delivery = CompletableFuture.runAsync(() -> send(registered, "delivery"));
    try {
      assertThat(firstIsWriting.await(10, TimeUnit.SECONDS)).isTrue();
      send(registered, "receipt");
    } finally {
      release.countDown();
    }
    delivery.get(10, TimeUnit.SECONDS);

    assertThat(arrived).isEqualTo(List.of("delivery", "receipt"));
  }

  private void send(WebSocketSession session, String payload) {
    sender.send(session, new TextMessage(payload), "Delivery", "no-id");
  }

  private static WebSocketSession session(String id) {
    WebSocketSession session = mock(WebSocketSession.class);
    when(session.getId()).thenReturn(id);
    return session;
  }
}
