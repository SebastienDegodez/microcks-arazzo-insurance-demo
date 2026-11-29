using System.Collections.Concurrent;
using System.Text.Json.Serialization;

namespace PastryOrderSaga;

public record OrderRequest(string Pastry, int Quantity, string Card);

public class Order(string id, OrderRequest request)
{
    public string Id { get; } = id;
    public string Status { get; private set; } = "PENDING";
    public string? Reason { get; private set; }
    public bool? StockReleased { get; private set; }
    public string? DeliveryId { get; private set; }

    // What was ordered stays inside the saga: the card is never shown back.
    [JsonIgnore] public string Pastry { get; } = request.Pastry;
    [JsonIgnore] public int Quantity { get; } = request.Quantity;
    [JsonIgnore] public string Card { get; } = request.Card;

    public void Confirm(string deliveryId)
    {
        DeliveryId = deliveryId;
        Status = "CONFIRMED";
    }

    public void Cancel(string reason, bool stockReleased)
    {
        Reason = reason;
        StockReleased = stockReleased;
        Status = "CANCELLED";
    }
}

public class OrderStore
{
    private readonly ConcurrentDictionary<string, Order> orders = new();
    private int sequence = 1000;

    public Order Create(OrderRequest request)
    {
        var order = new Order($"ord-{Interlocked.Increment(ref sequence)}", request);
        orders[order.Id] = order;
        return order;
    }

    public Order? Find(string id) => orders.GetValueOrDefault(id);
}
