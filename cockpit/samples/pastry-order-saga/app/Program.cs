using System.Text.Json.Serialization;
using PastryOrderSaga;

var builder = WebApplication.CreateBuilder(args);

// The dependencies of the saga. In the demo, Microcks mocks all three of them.
var dependencies = builder.Configuration.GetSection("Dependencies");
builder.Services.AddHttpClient("stock", c => c.BaseAddress = new Uri(dependencies["Stock"]!));
builder.Services.AddHttpClient("payment", c => c.BaseAddress = new Uri(dependencies["Payment"]!));
builder.Services.AddHttpClient("delivery", c => c.BaseAddress = new Uri(dependencies["Delivery"]!));

builder.Services.AddSingleton<OrderStore>();
builder.Services.AddSingleton<OrderSaga>();
builder.Services.ConfigureHttpJsonOptions(o =>
    o.SerializerOptions.DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull);

var app = builder.Build();

// Accept the order, answer at once, and let its saga run in the background.
app.MapPost("/orders", (OrderRequest request, OrderStore store, OrderSaga saga) =>
{
    var order = store.Create(request);
    _ = Task.Run(() => saga.RunAsync(order));
    return Results.Accepted($"/orders/{order.Id}", order);
});

app.MapGet("/orders/{id}", (string id, OrderStore store) =>
    store.Find(id) is { } order ? Results.Ok(order) : Results.NotFound());

app.Run();
