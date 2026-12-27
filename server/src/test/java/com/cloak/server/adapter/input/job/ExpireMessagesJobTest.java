package com.cloak.server.adapter.input.job;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import com.cloak.server.usecase.ExpireMessagesUseCase;
import java.util.function.BooleanSupplier;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;

@ExtendWith(OutputCaptureExtension.class)
class ExpireMessagesJobTest {

  private final ExpireMessagesUseCase useCase = mock(ExpireMessagesUseCase.class);
  private final ExpireMessagesJob job = new ExpireMessagesJob(useCase);

  @Test
  void exception_isLoggedByClassOnly(CapturedOutput output) {
    when(useCase.expireAll(any())).thenThrow(new IllegalStateException("names-a-person"));

    assertThatCode(job::run).doesNotThrowAnyException();

    assertThat(output.getAll())
        .contains("java.lang.IllegalStateException")
        .doesNotContain("names-a-person");
  }

  @Test
  void stop_isToldToTheRun_untilTheNextStart() {
    BooleanSupplier[] stopping = new BooleanSupplier[1];
    when(useCase.expireAll(any()))
        .thenAnswer(
            call -> {
              stopping[0] = call.getArgument(0);
              return 0;
            });
    job.start();
    job.run();
    assertThat(stopping[0].getAsBoolean()).isFalse();

    job.stop();
    assertThat(stopping[0].getAsBoolean()).isTrue();

    job.start();
    assertThat(stopping[0].getAsBoolean()).isFalse();
  }
}
