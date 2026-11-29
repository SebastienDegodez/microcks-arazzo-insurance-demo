using System.Net;

namespace PastryOrderSaga;

/// <summary>
/// Reserves the pastries, authorizes the payment, then schedules the delivery. When the payment is refused, it
/// compensates by releasing the reservation, and cancels the order.
/// </summary>
public class OrderSaga(IHttpClientFactory clients, IConfiguration configuration, ILogger<OrderSaga> logger)
{
    private const decimal UnitPrice = 2.5m;

    private readonly TimeSpan stepDelay =
        TimeSpan.FromMilliseconds(configuration.GetValue("Saga:StepDelayMilliseconds", 600));

    // Demo switch: run with --Saga:Compensate=false to ship the bug the Arazzo contract must catch.
    private readonly bool compensate = configuration.GetValue("Saga:Compensate", true);

    public async Task RunAsync(Order order)
    {
        var stock = clients.CreateClient("stock");
        var payment = clients.CreateClient("payment");
        var delivery = clients.CreateClient("delivery");
        try
        {
            // 1. Reserve the pastries.
            await Task.Delay(stepDelay);
            logger.LogInformation("{Order} 1/3 reserve {Quantity} x {Pastry}", order.Id, order.Quantity, order.Pastry);
            var reserved = await stock.PostAsJsonAsync("reservations", new { order.Pastry, order.Quantity });
            Trace(order, reserved);
            reserved.EnsureSuccessStatusCode();
            var reservation = await reserved.Content.ReadFromJsonAsync<Reservation>();
            logger.LogInformation("{Order}     reserved as {Reservation}", order.Id, reservation!.ReservationId);

            // 2. Authorize the payment.
            await Task.Delay(stepDelay);
            var amount = order.Quantity * UnitPrice;
            logger.LogInformation("{Order} 2/3 pay {Amount}", order.Id, amount);
            var paid = await payment.PostAsJsonAsync("payments", new { amount, card = order.Card });
            Trace(order, paid);
            if (paid.StatusCode == HttpStatusCode.PaymentRequired && !compensate)
            {
                logger.LogWarning("{Order}     payment refused, reservation {Reservation} kept", order.Id,
                    reservation.ReservationId);
                order.Cancel("PAYMENT_REFUSED", stockReleased: false);
                return;
            }
            if (paid.StatusCode == HttpStatusCode.PaymentRequired)
            {
                // Compensation: release what step 1 reserved.
                logger.LogWarning("{Order}     payment refused, release {Reservation}", order.Id,
                    reservation.ReservationId);
                var released = await stock.DeleteAsync($"reservations/{reservation.ReservationId}");
                Trace(order, released);
                order.Cancel("PAYMENT_REFUSED", stockReleased: released.IsSuccessStatusCode);
                logger.LogWarning("{Order} CANCELLED (stock released: {Released})", order.Id,
                    released.IsSuccessStatusCode);
                return;
            }
            paid.EnsureSuccessStatusCode();

            // 3. Schedule the delivery.
            await Task.Delay(stepDelay);
            logger.LogInformation("{Order} 3/3 schedule the delivery", order.Id);
            var scheduled = await delivery.PostAsJsonAsync("deliveries",
                new { orderId = order.Id, order.Pastry, order.Quantity });
            Trace(order, scheduled);
            scheduled.EnsureSuccessStatusCode();
            var scheduledDelivery = await scheduled.Content.ReadFromJsonAsync<Delivery>();
            order.Confirm(scheduledDelivery!.DeliveryId);
            logger.LogInformation("{Order} CONFIRMED, delivery {Delivery}", order.Id, scheduledDelivery.DeliveryId);
        }
        catch (Exception e)
        {
            logger.LogError(e, "{Order} saga failed", order.Id);
            order.Cancel("SAGA_FAILED", stockReleased: false);
        }
    }

    // Tells which URL the saga really called, so the demo shows it talks to the Microcks mocks.
    private void Trace(Order order, HttpResponseMessage response) =>
        logger.LogInformation("{Order}     {Method} {Url} -> {Status}", order.Id, response.RequestMessage!.Method,
            response.RequestMessage.RequestUri, (int)response.StatusCode);

    private record Reservation(string ReservationId);

    private record Delivery(string DeliveryId);
}
